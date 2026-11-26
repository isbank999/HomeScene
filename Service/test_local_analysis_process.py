import os,sys,tempfile,time,unittest
from pathlib import Path
from unittest.mock import patch
from contract import Failure
from local_furniture_analysis import run_process


class LocalProcessTests(unittest.TestCase):
    def test_provider_environment_is_not_inherited(self):
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)/'child.log'
            with patch.dict(os.environ,{'HOMESCENE_TEST_PRIVATE_VALUE':'synthetic-test-only'}):
                run_process([sys.executable,'-c',"import os; print(os.getenv('HOMESCENE_TEST_PRIVATE_VALUE','absent'))"],path,lambda:True)
            self.assertEqual(path.read_text().strip(),'absent')

    def test_cancel_stops_descendants_before_their_late_write(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory);ready=root/'ready';late=root/'late'
            child="import signal,time; from pathlib import Path; signal.signal(signal.SIGTERM,signal.SIG_IGN); Path("+repr(str(ready))+").touch(); time.sleep(1.4); Path("+repr(str(late))+").touch()"
            parent="import subprocess,sys,time; subprocess.Popen([sys.executable,'-c',"+repr(child)+"]); time.sleep(20)"
            started=time.monotonic()
            def current():return not ready.exists() and time.monotonic()-started<5
            with self.assertRaises(Failure):run_process([sys.executable,'-c',parent],root/'child.log',current)
            self.assertTrue(ready.exists());time.sleep(1.6);self.assertFalse(late.exists())


if __name__=='__main__':unittest.main()
