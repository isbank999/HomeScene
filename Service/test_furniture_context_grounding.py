import copy,unittest
from contract import Failure,canonical,sha
from furniture_context_grounding import context_item,project,VERSION
from furniture_reference_context import VERSION as CONTEXT_VERSION
from furniture_part_evidence import PROTOCOL

def fixture():
    original={'sourceObjectID':'object','photoID':'p','photoDigest':'a'*64,'sourceCategory':'bed',
        'cropDigest':'b'*64,'uprightImageSize':[1000,800],'uprightCropRect':[200,150,800,750],
        'cropImageSize':[300,300],'projectionPolygon':[[.2,.1875],[.8,.1875],[.8,.9375],[.2,.9375]],'geometryDigest':'d'*64}
    context={**copy.deepcopy({k:original[k] for k in ('sourceObjectID','photoID','photoDigest','uprightImageSize','projectionPolygon')}),
        'version':CONTEXT_VERSION,'contextDigest':'c'*64,'contextImageSize':[500,400],
        'sourceGeometryDigest':'d'*64,'materialSamplingAllowed':False,'pixelsOutsideTargetAttributed':False}
    derived=context_item(original,context,'source-owned-context.jpg')
    row={**{k:v for k,v in derived.items() if k!='path'},'status':'detected','groups':[
        {'name':g,'labels':PROTOCOL['categories']['bed'][g],'detections':[]} for g in ('category','parts','accessories')]}
    d={'label':'a headboard.','score':.7,'box':{'xmin':125,'ymin':125,'xmax':200,'ymax':200}}
    row['groups'][1]['detections'].append(d);return original,context,derived,row

class FurnitureContextGroundingTests(unittest.TestCase):
    def test_affine_mapping_preserves_crop_origin_scale_and_provenance(self):
        o,c,i,r=fixture();before=copy.deepcopy((o,c,i,r));result=project(o,c,i,r,detector_digest='e'*64)
        d=result['groups'][1]['detections'][0]
        self.assertEqual(d['box'],{'xmin':25,'ymin':50,'xmax':100,'ymax':125})
        self.assertEqual(result['version'],VERSION);self.assertEqual(result['cropDigest'],o['cropDigest'])
        self.assertEqual(result['sourceContextDigest'],c['contextDigest']);self.assertFalse(result['partIdentityVerified'])
        self.assertEqual((o,c,i,r),before)

    def test_outside_part_is_retained_as_unknown_not_forced_into_target(self):
        o,c,i,r=fixture();r['groups'][1]['detections'][0]['box']={'xmin':150,'ymin':0,'xmax':250,'ymax':50}
        result=project(o,c,i,r,detector_digest='e'*64)
        self.assertEqual(result['groups'][1]['detections'],[])
        self.assertEqual(result['outsideOrEmptyRegions'][0]['status'],'outside-measured-crop-unknown-attribution')
        self.assertEqual(result['geometryOverrides'],[])

    def test_partial_part_records_clipping_without_claiming_visibility(self):
        o,c,i,r=fixture();r['groups'][1]['detections'][0]['box']={'xmin':50,'ymin':50,'xmax':200,'ymax':200}
        result=project(o,c,i,r,detector_digest='e'*64);p=result['groups'][1]['detections'][0]['contextProjection']
        self.assertLess(p['retainedInMeasuredCropFraction'],1);self.assertFalse(p['projectedOverlapProvesVisibility'])

    def test_foreign_frame_geometry_labels_or_pixels_do_not_bind(self):
        for mode in ('photo','crop','geometry','polygon','size','label','nonfinite'):
            o,c,i,r=fixture()
            if mode=='photo':r['photoDigest']='f'*64
            if mode=='crop':i['cropDigest']='f'*64
            if mode=='geometry':o['geometryDigest']='f'*64
            if mode=='polygon':c['projectionPolygon'][0][0]+=.1
            if mode=='size':r['cropImageSize']=[100,100]
            if mode=='label':r['groups'][1]['detections'][0]['label']='bed headboard chair'
            if mode=='nonfinite':r['groups'][1]['detections'][0]['box']['xmin']=float('nan')
            with self.assertRaises(Failure):project(o,c,i,r,detector_digest='e'*64)

    def test_budget_omission_does_not_turn_into_empty_success(self):
        o,c,i,r=fixture();r.update(status='not-evaluated-budget',groups=[])
        result=project(o,c,i,r,detector_digest='e'*64)
        self.assertEqual(result['status'],'not-evaluated-budget');self.assertEqual(result['groups'],[])

    def test_runtime_ulp_drift_does_not_relax_source_or_pixel_geometry(self):
        o,c,i,r=fixture();c['projectionPolygon'][0][0]+=1e-16
        result=project(o,c,i,r,detector_digest='e'*64)
        self.assertEqual(result['groups'][1]['detections'][0]['box'],{'xmin':25,'ymin':50,'xmax':100,'ymax':125})
        c['projectionPolygon'][0][0]+=.000001
        with self.assertRaises(Failure):project(o,c,i,r,detector_digest='e'*64)

if __name__=='__main__':unittest.main()
