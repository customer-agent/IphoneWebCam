#!/usr/bin/env python3
"""Sign, verify and USB-install LANCam without changing the phone's iOS version."""
import argparse
import datetime
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--team', required=True, help='Apple signing team ID from Xcode')
    parser.add_argument('--bundle-id', required=True, help='Unique app bundle ID')
    parser.add_argument('--udid', required=True, help='Connected iPhone UDID')
    parser.add_argument('--developer-image', type=Path, help='Optional matching Apple-signed DeveloperDiskImage.dmg')
    parser.add_argument('--build-only', action='store_true', help='Verify signed app without installing')
    args = parser.parse_args()
    if sys.platform != 'darwin':
        parser.error('Run on the Mac connected to the iPhone.')
    if not args.build_only and not shutil.which('ios-deploy'):
        parser.error('ios-deploy is required; install it with brew install ios-deploy.')
    if args.developer_image:
        subprocess.run(['ideviceimagemounter', '-u', args.udid, 'mount', str(args.developer_image.resolve())], check=True)
    output = ROOT / 'build' / 'physical-device'
    output.mkdir(parents=True, exist_ok=True)
    log = output / 'build.log'
    command = [
        'xcodebuild', '-project', str(ROOT / 'ios' / 'LANCam.xcodeproj'),
        '-scheme', 'LANCam', '-configuration', 'Debug', '-sdk', 'iphoneos',
        '-destination', 'platform=iOS,id=' + args.udid,
        '-derivedDataPath', str(output / 'DerivedData'),
        '-allowProvisioningUpdates', '-allowProvisioningDeviceRegistration',
        'DEVELOPMENT_TEAM=' + args.team, 'PRODUCT_BUNDLE_IDENTIFIER=' + args.bundle_id, 'build',
    ]
    print('Building for the connected phone. Build log: ' + str(log), flush=True)
    with log.open('w') as stream:
        result = subprocess.run(command, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT, timeout=1800)
    if result.returncode:
        lines = log.read_text(errors='replace').splitlines()
        print('\n'.join(line for line in lines if 'error:' in line or 'warning:' in line))
        raise RuntimeError('Signing/build failed; see ' + str(log))
    app = output / 'DerivedData' / 'Build' / 'Products' / 'Debug-iphoneos' / 'LANCam.app'
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    if info['CFBundleIdentifier'] != args.bundle_id:
        raise RuntimeError('Built bundle ID differs from requested bundle ID.')
    profile = plistlib.loads(subprocess.check_output(['security', 'cms', '-D', '-i', str(app / 'embedded.mobileprovision')]))
    if args.udid not in profile.get('ProvisionedDevices', []):
        raise RuntimeError('The provisioning profile does not include this phone.')
    if args.team not in profile.get('TeamIdentifier', []):
        raise RuntimeError('The provisioning profile uses a different signing team.')
    if profile['ExpirationDate'] <= datetime.datetime.utcnow():
        raise RuntimeError('The provisioning profile has expired.')
    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
    print('Signed app verified; minimum iOS: ' + info['MinimumOSVersion'], flush=True)
    print('Profile expires (UTC): ' + profile['ExpirationDate'].isoformat(), flush=True)
    print('App: ' + str(app), flush=True)
    if not args.build_only:
        subprocess.run(['ios-deploy', '--id', args.udid, '--bundle', str(app), '--timeout', '20'], check=True, timeout=300)
        print('Installed. Open the app on the phone; complete developer trust if iOS asks.')


if __name__ == '__main__':
    try:
        main()
    except (OSError, RuntimeError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
