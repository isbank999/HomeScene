import copy
import unittest

from furniture_photo_evidence import build_report, project_box, area


I=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]


def fixture():
    anchors=[{'id':'00000000-0000-0000-0000-00000000000'+str(i),'kind':'opening'} for i in range(1,4)]
    matrix=I.copy();matrix[14]=-3
    obj={'id':'chair','kind':'furniture','category':'chair','dimensions':[2,2,2],'transform':matrix}
    floor=I.copy();floor[13]=-2
    room={'id':'room','height':4,'sourceObjects':anchors+[obj,{'id':'floor','kind':'floor','dimensions':[8,.01,8],'transform':floor}],
          'plan':{'vertices':[{'id':str(i),'x':x,'z':z} for i,(x,z) in enumerate([(-4,-8),(4,-8),(4,2),(-4,2)])],'thickness':.1,'openings':[]}}
    layout={'id':'layout','coordinateSessionID':'session','rooms':[room]}
    photo={'id':'photo','roomID':'room','width':400,'height':400,'digest':'b'*64,
           'poseAlignmentStatus':'matched-source-objects',
           'pose':{'transform':I.copy(),'intrinsics':[200,0,0,0,200,0,200,200,1],'displayRotation':0,'coordinateSessionID':'session'},
           'poseAlignment':{'version':'scan-to-layout-rigid-v1','roomID':'room','layoutID':'layout','sourceRoomDigest':'a'*64,
                            'layoutManuallyAdjusted':False,'anchorIDs':[a['id'] for a in anchors],
                            'captureToLayout':I.copy(),'captureCamera':I.copy(),'rmsResidual':0,'maxResidual':0}}
    return {'layout':layout,'photos':[photo]},obj


class FurniturePhotoEvidenceTests(unittest.TestCase):
    def test_known_projection_and_resize(self):
        source,obj=fixture();photo=source['photos'][0]
        p,f=project_box(photo,obj)
        self.assertEqual(set(p),{(.25,.25),(.75,.25),(.75,.75),(.25,.75)})
        self.assertEqual(f,1)
        photo['width']=photo['height']=800
        photo['pose']['intrinsics']=[400,0,0,0,400,0,400,400,1]
        self.assertEqual(project_box(photo,obj),(p,f))

    def test_all_display_rotations(self):
        source,obj=fixture();obj['transform'][12]=.8
        from photo_surfaces import displayed
        p,_=project_box(source['photos'][0],obj)
        for rotation in (90,180,270):
            source['photos'][0]['pose']['displayRotation']=rotation
            q,_=project_box(source['photos'][0],obj)
            self.assertEqual(set(q),set(displayed(v,rotation) for v in p))

    def test_near_plane_and_behind_camera(self):
        source,obj=fixture();obj['transform'][14]=-.5
        poly,_=project_box(source['photos'][0],obj)
        self.assertAlmostEqual(area(poly),1)
        obj['transform'][14]=3
        self.assertEqual(project_box(source['photos'][0],obj),([],0))

    def test_no_depth_never_proves_visibility_and_source_unchanged(self):
        source,_=fixture();before=copy.deepcopy(source)
        report=build_report(source);c=report['objects'][0]['candidates'][0]
        self.assertEqual(c['grade'],'projection-candidate')
        self.assertFalse(c['visibilityVerified']);self.assertFalse(c['semanticIdentityVerified'])
        self.assertEqual(c['occlusionEstimate']['potentiallyBlockedFraction'],0)
        self.assertEqual(source,before);self.assertEqual(report,build_report(source))

    def test_front_blocker_is_only_potential_occlusion(self):
        source,_=fixture();matrix=I.copy();matrix[14]=-1
        source['layout']['rooms'][0]['sourceObjects'].append({'id':'blocker','kind':'furniture','category':'storage','dimensions':[4,4,.1],'transform':matrix})
        report=build_report(source)
        c=next(o for o in report['objects'] if o['sourceObjectID']=='chair')['candidates'][0]
        self.assertEqual(c['reason'],'potentially-fully-occluded')
        self.assertEqual(c['rankingScore'],0);self.assertFalse(c['visibilityVerified'])

    def test_bad_alignment_session_calibration_and_legacy_abstain(self):
        for change in ('alignment','session','intrinsics','legacy'):
            source,_=fixture();p=source['photos'][0]
            if change=='alignment':p['pose']['transform'][12]=1
            if change=='session':p['pose']['coordinateSessionID']='other'
            if change=='intrinsics':p['pose']['intrinsics'][3]=1
            if change=='legacy':p.pop('poseAlignmentStatus')
            self.assertEqual(build_report(source)['objects'][0]['candidates'][0]['grade'],'unusable',change)

    def test_budget_is_reported_not_silently_truncated(self):
        source,_=fixture();source['photos']=[{**source['photos'][0],'id':str(i)} for i in range(514)]
        report=build_report(source)
        self.assertEqual(report['unevaluatedPairs'],2)
        self.assertEqual(len(report['objects'][0]['candidates']),512)


if __name__=='__main__':unittest.main()
