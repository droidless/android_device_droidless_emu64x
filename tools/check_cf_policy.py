#!/usr/bin/env python3
"""Compile, or install/run/remove, isolated NSC probes on a Cuttlefish test guest."""
import os
from pathlib import Path
import secrets
import subprocess
import sys
import tempfile
import time
import zipfile

HERE: Path
SDK = Path(os.environ.get('DROIDLESS_ROOT', '/var/lib/vz/droidless')) / 'sdk'
TOOLS = SDK / 'android/build-tools/35.0.0'
JAR = SDK / 'android/platforms/android-35/android.jar'
os.environ['JAVA_HOME'] = str(SDK / 'jdk/current')
os.environ['PATH'] = f"{TOOLS}:{SDK}/jdk/current/bin:{os.environ['PATH']}"
ADB = ['adb', '-s', os.environ.get('ANDROID_SERIAL', '0.0.0.0:6520')]
# Bit order: global, localhost, IPv4 loopback, IPv6 loopback, lookalike, explicit domain.
CASES = [
    ('legacy', 27, '', '011100'),
    ('modern', 35, '', '011100'),
    ('allow', 35, 'android:usesCleartextTraffic="true"', '111111'),
    ('deny', 27, 'android:usesCleartextTraffic="false"', '000000'),
    ('domains', 35, 'android:networkSecurityConfig="@xml/net"', '011101'),
    ('base', 27, 'android:networkSecurityConfig="@xml/net"', '000001'),
]
JAVA = '''package org.droidless.probe;
import android.app.Activity;
import android.os.Bundle;
import android.security.NetworkSecurityPolicy;
import android.util.Log;
public final class Probe extends Activity {
    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        NetworkSecurityPolicy policy = NetworkSecurityPolicy.getInstance();
        String result = policy.isCleartextTrafficPermitted() ? "1" : "0";
        for (String host : new String[]{"localhost", "127.0.0.1", "::1", "localhost.invalid", "explicit.invalid"}) {
            result += policy.isCleartextTrafficPermitted(host) ? "1" : "0";
        }
        try {
            int lights = getSystemService(android.hardware.lights.LightsManager.class).getLights().size();
            int groups = getSystemService(android.net.vcn.VcnManager.class).getConfiguredSubscriptionGroups().size();
            android.os.HardwarePropertiesManager hw = getSystemService(android.os.HardwarePropertiesManager.class);
            int sensors = hw.getFanSpeeds().length + hw.getCpuUsages().length
                    + hw.getDeviceTemperatures(0, 0).length;
            result += "/" + lights + "/" + groups + "/" + sensors;
        } catch (RuntimeException e) {
            result += "/" + e.getClass().getName();
        }
        Log.i("DroidlessProbe", getIntent().getStringExtra("run")+":"+getPackageName()+":"+result);
        finish();
    }
}
'''

def run(*args, cwd=None):
    return subprocess.run(args, cwd=cwd or HERE, check=True, timeout=120, stdout=subprocess.PIPE, text=True).stdout.strip()


def package(name):
    return 'org.droidless.probe.r27.' + name


def build():
    (HERE/'Probe.java').write_text(JAVA)
    run('javac', '--release', '8', '-cp', JAR, 'Probe.java')
    run('d8', '--min-api', '26', '--lib', JAR, '--output', HERE, 'Probe.class')
    key = HERE / ('debug-' + secrets.token_hex(6) + '.p12')
    os.environ['PROBE_PW'] = secrets.token_hex(24)
    try:
        run('keytool','-genkeypair','-keystore',key,'-alias','probe','-keyalg','RSA','-keysize','2048',
            '-storepass:env','PROBE_PW','-validity','2','-dname','CN=Droidless temporary test')
        for name, sdk, attrs, _ in CASES:
            folder = HERE / name
            folder.mkdir(exist_ok=True)
            manifest = f'''<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="{package(name)}">
                <uses-sdk android:minSdkVersion="26" android:targetSdkVersion="{sdk}" />
                <application {attrs}>
                    <activity android:name="org.droidless.probe.Probe" android:exported="true" android:excludeFromRecents="true" />
                </application></manifest>'''
            (folder/'AndroidManifest.xml').write_text(manifest)
            resources = []
            if 'networkSecurityConfig' in attrs:
                path = folder / 'res/xml'
                path.mkdir(parents=True,exist_ok=True)
                base = '<base-config cleartextTrafficPermitted="false" />' if name == 'base' else ''
                (path/'net.xml').write_text(f'''<network-security-config>{base}
                    <domain-config cleartextTrafficPermitted="true"><domain>explicit.invalid</domain></domain-config>
                    </network-security-config>''')
                run('aapt2','compile','--dir','res','-o','res.zip',cwd=folder)
                resources = ['res.zip']
            run('aapt2','link','-o','base.apk','-I',JAR,'--manifest','AndroidManifest.xml',*resources,cwd=folder)
            with zipfile.ZipFile(folder/'base.apk','a') as z:
                z.write(HERE/'classes.dex','classes.dex')
            run('zipalign','-f','4','base.apk','aligned.apk',cwd=folder)
            run('apksigner','sign','--ks',key,'--ks-pass','env:PROBE_PW','--out','probe.apk','aligned.apk',cwd=folder)
            run('apksigner','verify','probe.apk',cwd=folder)
            print('Verified APK',name,(folder/'probe.apk').stat().st_size,flush=True)
    finally:
        key.unlink(missing_ok=True)


def verify():
    assert run(*ADB,'shell','getprop','ro.droidless.round') == os.environ.get('DROIDLESS_EXPECTED_ROUND', '28')
    failures=[]
    for name, sdk, attrs, expected in CASES:
        pkg=package(name)
        assert not run(*ADB,'shell','pm','list','packages',pkg), pkg
        token=secrets.token_hex(8)
        # Avoid Incremental FS passing shell sockets to system_server. A regular
        # push install exercises the verifier without shell-socket getopt AVCs.
        result = run(*ADB, 'install', '--no-incremental', '--no-streaming',
                     HERE / name / 'probe.apk')
        assert 'Success' in result, result
        try:
            run(*ADB,'shell','am','start','-W','-n',pkg+'/org.droidless.probe.Probe','--es','run',token)
            time.sleep(.5)
            events=run(*ADB,'logcat','-d','-v','raw','-s','DroidlessProbe:I').splitlines()
            observed=[s.split(':')[-1] for s in events if s.startswith(token+':'+pkg+':')]
            expected += '/0/0/0'
            ok=observed==[expected]
            print(name,sdk,'expected',expected,'observed',observed,'PASS' if ok else 'FAIL',flush=True)
            if not ok: failures.append(name)
        finally:
            assert 'Success' in run(*ADB,'uninstall',pkg)
    if failures: raise SystemExit('Failed: '+str(failures))

if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('Assertions required; do not run with -O')
    if len(sys.argv) == 3 and sys.argv[1] in ('build', 'verify'):
        HERE = Path(sys.argv[2]).resolve()
        HERE.mkdir(parents=True, exist_ok=True)
        if sys.argv[1] == 'build':
            build()
        else:
            verify()
    elif len(sys.argv) == 1:
        with tempfile.TemporaryDirectory(prefix='cf-policy-') as folder:
            HERE = Path(folder)
            build()
            verify()
    else:
        raise SystemExit('usage: check_cf_policy.py [build|verify WORKDIR]')
