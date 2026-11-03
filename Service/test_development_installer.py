import contextlib,datetime,importlib.util,io,json,plistlib,subprocess,sys,tempfile,unittest
from pathlib import Path
from unittest.mock import patch

script=Path(__file__).resolve().parents[1]/'Scripts/install-ios-development.py'
spec=importlib.util.spec_from_file_location('installer',script);installer=importlib.util.module_from_spec(spec);spec.loader.exec_module(installer)


class InstallerResetTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup)
        self.root=Path(self.temp.name);self.app=self.root/'HomeScene.app';self.app.mkdir()
        (self.app/'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':'com.example.HomeScene','CFBundleExecutable':'HomeScene'}))
        (self.app/'HomeScene').write_bytes(b'fixture-app');self.out=self.root/'backup';self.commands=[];self.removed=False;self.fail_support=False;self.change_backup=False;self.fail_launch=False
    def transport(self,cmd,**kwargs):
        self.commands.append(cmd)
        if cmd[0]=='security':
            return subprocess.CompletedProcess(cmd,0,stdout=plistlib.dumps({'ExpirationDate':datetime.datetime.now()+datetime.timedelta(days=5)}))
        if cmd[0]=='codesign':return subprocess.CompletedProcess(cmd,0)
        result={};operation=cmd[3:5]
        if operation==['copy','from']:
            source=cmd[cmd.index('--source')+1];folder=Path(cmd[cmd.index('--destination')+1]);folder.mkdir(parents=True)
            if self.removed and self.fail_launch:return subprocess.CompletedProcess(cmd,1)
            if self.fail_support and source=='Library/Application Support':return subprocess.CompletedProcess(cmd,1)
            if not self.removed:(folder/'old-archive').write_bytes(source.encode())
            if self.change_backup and source=='Library/Preferences':(self.out/'before/old-archive').write_bytes(b'changed')
        elif operation==['info','files']:
            result={'files':[{'name':name,'resources':{'isDirectory':True,'isSymbolicLink':False}} for name in ('Application Support','Preferences')]}
        elif operation==['uninstall','app']:
            self.assertTrue((self.out/'before-files.json').is_file());self.assertTrue((self.out/'before-support-files.json').is_file())
            self.assertTrue((self.out/'before-preferences/old-archive').is_file());self.removed=True
        elif operation==['process','launch'] and self.fail_launch:return subprocess.CompletedProcess(cmd,1)
        Path(cmd[cmd.index('--json-output')+1]).write_text(json.dumps({'info':{'outcome':'success'},'result':result}))
        return subprocess.CompletedProcess(cmd,0)
    def run_installer(self,reset=False):
        args=['installer','--device','fixture','--app',str(self.app),'--output-dir',str(self.out)]
        if reset:args+=['--reset-app-data','--reset-reason','direct human fixture instruction']
        with patch.object(sys,'argv',args),patch.object(installer.subprocess,'run',self.transport),contextlib.redirect_stdout(io.StringIO()):installer.main()
        return json.loads((self.out/'deployment.json').read_text())
    def test_regular_install_keeps_existing_data_and_never_uninstalls(self):
        report=self.run_installer();self.assertFalse(self.removed);self.assertTrue(report['installed']);self.assertEqual(report['missing'],[])
    def test_explicit_reset_is_backed_up_before_uninstall(self):
        report=self.run_installer(True);self.assertTrue(self.removed);self.assertTrue(report['launched'])
        self.assertTrue(report['restoredOrDeletedPhoneData']);self.assertTrue(report['resetBackup']['preferences'])
        self.assertEqual((self.out/'before/old-archive').read_bytes(),b'Documents')
    def test_failed_backup_prevents_reset(self):
        self.fail_support=True
        with self.assertRaises(RuntimeError):self.run_installer(True)
        self.assertFalse(self.removed)
    def test_changed_local_backup_prevents_reset(self):
        self.change_backup=True
        with self.assertRaises(RuntimeError):self.run_installer(True)
        self.assertFalse(self.removed)
    def test_missing_post_launch_folder_does_not_hide_the_launch_failure(self):
        self.fail_launch=True
        with self.assertRaisesRegex(RuntimeError,'launch failed'):self.run_installer(True)
        report=json.loads((self.out/'deployment.json').read_text())
        self.assertIn('launchError',report);self.assertIn('postInstallVerificationError',report)
        self.assertTrue(report['installed']);self.assertFalse(report['launched'])


if __name__=='__main__':unittest.main()
