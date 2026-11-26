import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from PIL import Image
from contract import sha
from test_furniture_photo_evidence import fixture

spec=importlib.util.spec_from_file_location('photo_evidence_report',Path(__file__).resolve().parents[1]/'Scripts/photo-evidence-report.py')
report=importlib.util.module_from_spec(spec);spec.loader.exec_module(report)


class ReportTests(unittest.TestCase):
    def test_actual_candidate_overlay_and_source_preservation(self):
        source,_=fixture();image=io.BytesIO();Image.new('RGB',(400,400),(120,130,140)).save(image,format='JPEG')
        data=image.getvalue();source['photos'][0]['digest']=sha(data)
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp);photo=root/'input.jpg';photo.write_bytes(data)
            summary=report.run(source,{'photo':str(photo)},root/'report')
            self.assertEqual(summary['overlayCount'],1);self.assertEqual(summary['overlayErrors'],[])
            self.assertEqual(summary['aiCalls'],0);self.assertEqual(photo.read_bytes(),data)
            self.assertIn('object-000-view-0.jpg',(root/'report/index.html').read_text())
            with self.assertRaises(FileExistsError):report.run(source,{'photo':str(photo)},root/'report')

    def test_modified_photo_is_not_rendered(self):
        source,_=fixture()
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp);photo=root/'wrong.jpg';photo.write_bytes(b'changed')
            summary=report.run(source,{'photo':str(photo)},root/'report')
            self.assertEqual(summary['overlayCount'],0)
            self.assertEqual(summary['referenceRanking']['failedPhotos'],1)


if __name__=='__main__':unittest.main()
