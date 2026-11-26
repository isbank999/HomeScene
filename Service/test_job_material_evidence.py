import base64,copy,io,json,struct,tempfile,unittest
from pathlib import Path
from PIL import Image
from contract import Failure,canonical,sha
from job_material_evidence import prepare,consume
from test_furniture_foreground_evidence import sample


def fixture():
    source,_,_,_=sample();source['inputDigest']=sha(b'local-material-fixture')
    photo=source['photos'][0];out=io.BytesIO();Image.new('RGB',(400,400),'#9F653A').save(out,format='JPEG')
    data=out.getvalue();photo.update(digest=sha(data),bytes=len(data))
    raw=struct.pack('<2304H',*([2100]*2304));value=sha(b'48x48:'+raw)
    photo['pose']['depth']={'width':48,'height':48,'millimeters':base64.b64encode(raw).decode()}
    photo['depthDigest']=value;photo['depthEvidence'].update(photoDigest=photo['digest'],depthDigest=value,
        sourceDepthDigest=value,sourceWidth=48,sourceHeight=48)
    return source,data


def segmentation(packet):
    resources={};observations=[]
    for n,item in enumerate(packet['items']):
        labels=bytes([1]*1024);name=f'mask-{n}.bin';resources[name]=labels
        out=io.BytesIO();Image.new('RGBA',tuple(item['cropImageSize']),(160,100,60,255)).save(out,format='PNG')
        image=out.getvalue();picture=f'instance-{n}-1.png';resources[picture]=image
        observations.append({**{k:item[k] for k in ('sourceObjectID','photoID','photoDigest','cropDigest')},
            'status':'segmented','mask':{'width':32,'height':32,'file':name,'digest':sha(labels)},
            'instances':[{'id':1,'file':picture,'digest':sha(image),'status':'exported'}]})
    return {'provider':'AppleVisionForeground','requestRevision':1,'packetDigest':sha(canonical(packet)),
            'reportDigest':packet['reportDigest'],'observations':observations},lambda r:resources[r['file']]


class JobMaterialTests(unittest.TestCase):
    def test_app_transport_fixture_builds_profiles_without_geometry_edits(self):
        source,data=fixture();before=copy.deepcopy(source)
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)/'evidence';p=prepare(source,lambda _:data,path)
            self.assertEqual(len(p['items']),1);self.assertTrue(p['automaticCropsOnly'])
            s,reader=segmentation(p);r=consume(source,p,s,reader,lambda _:data,path)
            self.assertEqual(r['materialObservationCount'],1);self.assertEqual(r['providerRequests'],0)
            profile=json.loads((path/r['profiles'][0]['path']).read_bytes())
            obj=next(o for o in profile['objects'] if o['kind']=='furniture')
            pixel=Image.open(io.BytesIO(data)).convert('RGB').getpixel((200,200))
            self.assertEqual(obj['observedColour'],'#'+''.join(f'{v:02X}' for v in pixel));self.assertFalse(obj['assetSelectionAllowed'])
            self.assertFalse(profile['semanticCategoryDetectorUsed']);self.assertFalse(profile['accessoryExclusionPerformed'])
            self.assertEqual(source,before)

    def test_legacy_or_foreign_depth_is_unknown_and_never_requests_segmentation(self):
        for mode in ('legacy','wrong-photo'):
            source,data=fixture()
            if mode=='legacy':source['photos'][0].pop('depthEvidence')
            else:source['photos'][0]['depthEvidence']['photoDigest']='f'*64
            with tempfile.TemporaryDirectory() as directory:
                path=Path(directory)/'evidence';p=prepare(source,lambda _:data,path);self.assertEqual(p['items'],[])
                s,reader=segmentation(p);r=consume(source,p,s,reader,lambda _:data,path)
                self.assertEqual(r['materialObservationCount'],0)
                profile=json.loads((path/r['profiles'][0]['path']).read_bytes())
                self.assertTrue(all(o['observedColour'] is None for o in profile['objects']))

    def test_foreign_masks_stale_source_and_manual_crops_are_rejected(self):
        for mode in ('mask','source','crop','missing-result'):
            source,data=fixture()
            with tempfile.TemporaryDirectory() as directory:
                path=Path(directory)/'evidence';p=prepare(source,lambda _:data,path);s,reader=segmentation(p)
                if mode=='mask':s['observations'][0]['photoDigest']='f'*64
                if mode=='source':source['layout']['rooms'][0]['sourceObjects'][-1]['transform'][12]=99
                if mode=='crop':p['items'][0]['uprightCropRect'][0]+=1;s['packetDigest']=sha(canonical(p))
                if mode=='missing-result':s['observations']=[]
                with self.assertRaises(Failure):consume(source,p,s,reader,lambda _:data,path)

    def test_cancellation_does_not_finish_profiles(self):
        source,data=fixture()
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)/'evidence';p=prepare(source,lambda _:data,path);s,reader=segmentation(p)
            with self.assertRaises(Failure):consume(source,p,s,reader,lambda _:data,path,current=lambda:False)
            self.assertFalse((path/'profile-manifest.json').exists())

    def test_joint_category_and_part_adapter_preserves_unknown_material_type(self):
        from furniture_part_evidence import PROTOCOL,PROTOCOL_BYTES,slot_proposals
        source,data=fixture()
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)/'evidence';packet=prepare(source,lambda _:data,path);s,reader=segmentation(packet)
            item=packet['items'][0];w,h=item['cropImageSize']
            row={**{k:item[k] for k in ('sourceObjectID','photoID','photoDigest','cropDigest','sourceCategory','cropImageSize')},
                'status':'detected','groups':[{'name':name,'labels':PROTOCOL['categories']['chair'][name],'detections':[]} for name in ('category','parts','accessories')]}
            rect=lambda label:{'label':label,'score':.9,'box':{'xmin':0,'ymin':0,'xmax':w,'ymax':h}}
            row['groups'][0]['detections']=[rect('chair')];row['groups'][1]['detections']=[rect('chair seat')]
            detected={'version':PROTOCOL['version'],'protocolDigest':sha(PROTOCOL_BYTES),'packetDigest':sha(canonical(packet)),
                'provider':'LocalGroundingDINO','modelID':PROTOCOL['modelID'],'modelRevision':PROTOCOL['modelRevision'],'observations':[row]}
            r=consume(source,packet,s,reader,lambda _:data,path,detections=detected)
            self.assertEqual(r['materialObservationCount'],1);self.assertTrue(r['categoryDetectorUsed'])
            profile=json.loads((path/r['profiles'][0]['path']).read_bytes());parts=json.loads((path/r['profiles'][0]['partsPath']).read_bytes())
            self.assertEqual(parts['objects'][0]['roles'],[])
            evidence=next(o for o in profile['objects'] if o['kind']=='furniture')['observations'][0]['evidenceDigest']
            assets=json.loads((path/'asset-index.json').read_bytes())
            observed=json.loads((path/assets[evidence]['path']).read_bytes())['partMeasurements'][0]
            self.assertEqual(observed['surfaceSupport']['status'],'orientation-contradiction')
            self.assertIsNone(observed['observedColour']);self.assertFalse(parts['materialApplicationAllowed'])

    def test_context_is_bound_to_full_photo_and_cannot_be_relabelled_or_dropped(self):
        for mode in ('foreign-photo','bytes','drop-version','path'):
            source,data=fixture()
            with tempfile.TemporaryDirectory() as directory:
                path=Path(directory)/'evidence';packet=prepare(source,lambda _:data,path);s,reader=segmentation(packet)
                item=packet['items'][0];context=item['referenceContext']
                self.assertEqual(context['uprightImageSize'],[400,400]);self.assertFalse(context['materialSamplingAllowed'])
                if mode=='foreign-photo':context['photoDigest']='d'*64
                if mode=='bytes':(path/item['contextFile']).write_bytes(b'foreign image')
                if mode=='drop-version':packet.pop('referenceContextVersion')
                if mode=='path':item['contextFile']='../elsewhere.jpg'
                s['packetDigest']=sha(canonical(packet))
                with self.assertRaises(Failure):consume(source,packet,s,reader,lambda _:data,path)

    def test_pair_budget_gives_later_furniture_a_share(self):
        from furniture_photo_evidence import build_report
        source,data=fixture();photo=source['photos'][0]
        source['photos']=[{**photo,'id':f'photo-{i:03d}'} for i in range(240)]
        room=source['layout']['rooms'][0];obj=next(o for o in room['sourceObjects'] if o['kind']=='furniture')
        room['sourceObjects'] += [{**obj,'id':'other-'+str(i)} for i in range(3)]
        r=build_report(source);self.assertEqual([len(o['candidates']) for o in r['objects']],[128]*4)
        self.assertEqual(r['unevaluatedPairs'],448)


if __name__=='__main__':unittest.main()
