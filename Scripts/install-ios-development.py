#!/usr/bin/env python3
"""Install this project's signed build with local before/after data backups.

Does not build, restore, scan, or control any HomeKit device.
Uninstall is available ONLY through --reset-app-data with an explicit human
authorization reason, after fresh Documents/Support/Preferences backups.
Use a fresh output directory for every deployment and an explicit device id.
"""
import argparse
import datetime
import hashlib
import json
import os
import plistlib
import subprocess
from pathlib import Path


def inventory(root):
    return {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in root.rglob('*') if p.is_file()}


def has_application_support(result):
    entries = result.get('result', {}).get('files')
    if not isinstance(entries, list) or any(not isinstance(item, dict) for item in entries):
        raise RuntimeError('Library listing could not be verified; installation stopped.')
    matches = [item for item in entries if item.get('name') == 'Application Support']
    if not matches:
        return False
    if len(matches) != 1 or matches[0].get('resources', {}).get('isDirectory') is not True or \
            matches[0].get('resources', {}).get('isSymbolicLink') is not False:
        raise RuntimeError('Application Support is not a verified directory; installation stopped.')
    return True


def main():
    project = Path(__file__).resolve().parents[1]
    workspace = project.parent.parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--app', type=Path, default=workspace/'work/DeviceProducts/Debug-iphoneos/HomeScene.app')
    parser.add_argument('--output-dir', type=Path, required=True)
    parser.add_argument('--backup-timeout', type=int, default=120,
                        help='Seconds allowed for each Documents copy (15–300); Wi-Fi backups may need longer.')
    parser.add_argument('--reset-app-data',action='store_true',help='User-authorized clean start, after verified backups. Removes this development app and its container.')
    parser.add_argument('--reset-reason',help='Direct human instruction authorizing this clean start; required with --reset-app-data.')
    options = parser.parse_args()
    if not 15 <= options.backup_timeout <= 300:
        parser.error('--backup-timeout must be between 15 and 300 seconds')
    if options.reset_app_data and not (options.reset_reason or '').strip():
        parser.error('--reset-app-data requires a direct human authorization in --reset-reason')
    app = options.app.resolve()
    info = plistlib.loads((app/'Info.plist').read_bytes())
    bundle = info['CFBundleIdentifier']
    if bundle != 'com.example.HomeScene':
        raise SystemExit('This installer only targets the HomeScene development bundle.')
    destination = options.output_dir.resolve()
    destination.mkdir(parents=True, exist_ok=False)
    report = {'bundleIdentifier': bundle, 'deviceIdentifier': options.device,
              'backupTimeoutSeconds': options.backup_timeout,
              'installed': False, 'launched': False, 'restoredOrDeletedPhoneData': False,
              'scanOrHomeKitCommands': False}
    report['resetAppDataRequested']=options.reset_app_data
    if options.reset_app_data:report['resetAuthorization']=options.reset_reason
    names = ['Info.plist', info['CFBundleExecutable'], info['CFBundleExecutable']+'.debug.dylib']
    report['buildFilesSHA256'] = {name: hashlib.sha256((app/name).read_bytes()).hexdigest()
                                  for name in names if (app/name).is_file()}

    def run(name, command, timeout):
        with (destination/(name+'.log')).open('w') as output:
            result = subprocess.run(command, stdout=output, stderr=subprocess.STDOUT, timeout=timeout+10)
        if result.returncode:
            raise RuntimeError(f'{name} failed; see {destination/(name+".log")}')

    def device(name, command, timeout):
        run(name, ['xcrun', 'devicectl', 'device', *command[:2], '--device', options.device,
                   '--timeout', str(timeout), '--json-output', str(destination/(name+'.json')),
                   *command[2:]], timeout)
        result = json.loads((destination/(name+'.json')).read_text())
        if result.get('info', {}).get('outcome') != 'success':
            raise RuntimeError(f'{name} did not report success')
        return result

    def backup(name):
        device(name, ['copy', 'from', '--domain-type', 'appDataContainer',
                      '--domain-identifier', bundle, '--source', 'Documents',
                      '--destination', str(destination/name)], options.backup_timeout)
        files = inventory(destination/name)
        (destination/(name+'-files.json')).write_text(json.dumps(files, indent=2))
        return files

    def backup_support(name):
        listing = device(name+'-library', ['info', 'files', '--domain-type', 'appDataContainer',
                         '--domain-identifier', bundle, '--subdirectory', 'Library', '--no-recurse'], 30)
        present = has_application_support(listing)
        files = {}
        if present:
            device(name+'-support', ['copy', 'from', '--domain-type', 'appDataContainer',
                   '--domain-identifier', bundle, '--source', 'Library/Application Support',
                   '--destination', str(destination/(name+'-support'))], options.backup_timeout)
            files = inventory(destination/(name+'-support'))
        (destination/(name+'-support-files.json')).write_text(json.dumps(files, indent=2))
        return present, files

    def checkpoint():
        with (destination/'deployment.json').open('w') as output:
            json.dump(report,output,indent=2,ensure_ascii=False);output.flush();os.fsync(output.fileno())

    def reset_after_verified_backups(before,before_support):
        listing=device('before-preferences-library',['info','files','--domain-type','appDataContainer',
            '--domain-identifier',bundle,'--subdirectory','Library','--no-recurse'],30)
        entries=listing.get('result',{}).get('files');require_entries=isinstance(entries,list)
        if not require_entries:raise RuntimeError('Preferences listing could not be verified; reset stopped.')
        matches=[v for v in entries if v.get('name')=='Preferences']
        preferences={}
        if matches:
            if len(matches)!=1 or matches[0].get('resources',{}).get('isDirectory') is not True or matches[0].get('resources',{}).get('isSymbolicLink') is not False:
                raise RuntimeError('Preferences directory could not be verified; reset stopped.')
            device('before-preferences',['copy','from','--domain-type','appDataContainer','--domain-identifier',bundle,
                '--source','Library/Preferences','--destination',str(destination/'before-preferences')],options.backup_timeout)
            preferences=inventory(destination/'before-preferences')
        # Verify the actual local backup again before the destructive command.
        if inventory(destination/'before')!=before or inventory(destination/'before-support')!=before_support:
            raise RuntimeError('Local backup changed; reset stopped before uninstall.')
        report['resetBackup']={'documents':before,'applicationSupport':before_support,'preferences':preferences}
        report['resetStage']='backup-verified';checkpoint()
        report['resetStage']='uninstall-requested';checkpoint()
        device('uninstall',['uninstall','app',bundle],60)
        report['uninstalled']=True;report['restoredOrDeletedPhoneData']=True
        report['resetStage']='uninstalled';checkpoint()

    try:
        run('signature', ['codesign', '--verify', '--deep', '--strict', str(app)], 15)
        # A valid code signature can still embed an expired development profile.
        # Check before copying phone data or asking CoreDevice to install it.
        profile_data = subprocess.run(['security', 'cms', '-D', '-i', str(app/'embedded.mobileprovision')],
                                      capture_output=True, timeout=15)
        if profile_data.returncode:
            raise RuntimeError('The embedded provisioning profile could not be verified; installation stopped.')
        expiration = plistlib.loads(profile_data.stdout).get('ExpirationDate')
        if not isinstance(expiration, datetime.datetime):
            raise RuntimeError('The provisioning profile has no verified expiration; installation stopped.')
        expiration = expiration.replace(tzinfo=datetime.timezone.utc)
        report['provisioningProfileExpiresAtUTC'] = expiration.isoformat()
        if expiration <= datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(minutes=5):
            raise RuntimeError('The development profile is expired or expires within five minutes; renew it with the connected iPhone destination before installing.')
        before = backup('before')
        before_support_present, before_support = backup_support('before')
        if options.reset_app_data:reset_after_verified_backups(before,before_support)
        device('install', ['install', 'app', str(app)], 60)
        report['installed'] = True
        if options.reset_app_data:report['resetStage']='installed';checkpoint()
        try:
            device('launch', ['process', 'launch', '--terminate-existing', bundle], 30)
            report['launched'] = True
            if options.reset_app_data:report['resetStage']='launched';checkpoint()
        except Exception as error:
            report['launchError']=str(error)
            raise
        finally:
            try:
                after = backup('after')
                after_support_present, after_support = backup_support('after')
                report['beforeFiles'] = len(before)
                report['afterFiles'] = len(after)
                report['changedExisting'] = sorted(p for p in before.keys() & after.keys() if before[p] != after[p])
                report['added'] = sorted(after.keys() - before.keys())
                report['missing'] = sorted(before.keys() - after.keys())
                report['applicationSupport'] = {
                    'beforePresent': before_support_present, 'afterPresent': after_support_present,
                    'beforeFiles': len(before_support), 'afterFiles': len(after_support),
                    'changedExisting': sorted(p for p in before_support.keys() & after_support.keys()
                                              if before_support[p] != after_support[p]),
                    'added': sorted(after_support.keys() - before_support.keys()),
                    'missing': sorted(before_support.keys() - after_support.keys())}
                # Concurrent user edits are recorded, never rolled back or discarded.
            except Exception as error:
                report['postInstallVerificationError']=str(error)
                # An empty unstarted container may not have Documents yet.
                # Preserve the actual launch/trust error instead of hiding it.
                if 'launchError' not in report:raise
    except Exception as error:
        report['error'] = str(error)
        raise
    finally:
        (destination/'deployment.json').write_text(json.dumps(report, indent=2, ensure_ascii=False))
        print(json.dumps(report, ensure_ascii=False))


if __name__ == '__main__':
    main()
