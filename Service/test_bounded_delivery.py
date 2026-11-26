import base64
import copy
import unittest
from unittest.mock import patch
from contract import Failure,sha,canonical
from bounded_appearance import freeze_task,VERSION
from bounded_delivery import validate_audit,freeze_bundle,restore_bundle,validate_fit_record


class DeliveryTests(unittest.TestCase):
    def setUp(self):
        data=b'fixture'
        self.selection={'version':VERSION,'structureRevision':'a'*64,'objects':[
            {'sourceObjectID':'chair','assetID':'asset','assetRevision':'1','evidencePhotoIDs':['photo'],
             'finishes':{'seat':{'color':'#A36532','material':'leather'}}}]}
        self.ctx=dict(structure_revision='a'*64,
                      source_objects=[{'id':'chair','kind':'furniture','category':'chair','dimensions':[.7,.9,.6],'transform':list(range(16))}],
                      catalog={'asset':{'revision':'1','sha256':sha(data),'categories':['chair'],
                                       'finishSlots':{'seat':['leather']},'fitPolicy':{'assetYawRadians':0}}},
                      photo_ids=['photo'],assets={'asset':data})
        self.source={'boundedAppearance':{'selection':self.selection,'assets':{'asset':base64.b64encode(data).decode()}}}
        frozen=freeze_task(self.selection,**self.ctx)
        self.audit={'taskDigest':frozen['taskDigest'],'catalogDigest':frozen['catalogDigest'],
                    'bindingDigest':frozen['binding']['bindingDigest'],'structureRevision':'a'*64,
                    'selectionDigest':sha(canonical(self.selection)),'assetReports':[
                        {'sourceObjectID':'chair','assetSHA256':sha(data),'localEnvelope':[.7,.6,.9],
                         'anchorUnchanged':True,'protectedGeometryUnchanged':True,'fittedBounds':[[-.3,-.2,-.45],[.3,.2,.45]],
                         'uniformScale':1,'yawRadians':0,'finishes':[{'slot':'seat','color':'#A36532','material':'leather'}]}]}
        self.context_patch=patch('bounded_delivery.context',return_value=self.ctx);self.context_patch.start()
        self.addCleanup(self.context_patch.stop)

    def test_frozen_bundle_roundtrip_and_tampering(self):
        bundle=freeze_bundle(self.source,self.audit)
        self.assertEqual(restore_bundle({},bundle,self.audit)['boundedAppearance'],self.source['boundedAppearance'])
        bundle['payload']['selection']['objects'][0]['finishes']['seat']['color']='#000000'
        with self.assertRaises(Failure):restore_bundle({},bundle,self.audit)

    def test_rejects_wrong_digest_geometry_flags_bounds_and_finish(self):
        for field,value in [('assetSHA256','0'*64),('anchorUnchanged',False),
                            ('fittedBounds',[[-2,-.2,-.45],[.3,.2,.45]]),('yawRadians',1),
                            ('finishes',[{'slot':'seat','color':'#FFFFFF','material':'leather'}])]:
            audit=copy.deepcopy(self.audit);audit['assetReports'][0][field]=value
            with self.subTest(field=field),self.assertRaises(Failure):validate_audit(self.source,audit)

    def test_fit_record_matches_actual_asset_bounds(self):
        record={'sourceID':'chair','fitMode':'bounded-uniform','appearanceAssetSHA256':sha(b'fixture'),
                'localExtentsZUp':[.6,.4,.9],'localCenterZUp':[0,0,0]}
        self.assertTrue(validate_fit_record(record,self.audit))
        record['localExtentsZUp'][0]=2
        with self.assertRaises(Failure):validate_fit_record(record,self.audit)

    def test_legacy_job_cannot_receive_unrequested_assets(self):
        self.assertIsNone(validate_audit({},None))
        with self.assertRaises(Failure):validate_audit({},self.audit)


if __name__=='__main__':unittest.main()
