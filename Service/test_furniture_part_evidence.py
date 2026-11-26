import copy,unittest
from PIL import Image,ImageDraw
from contract import Failure,canonical,sha
from furniture_part_evidence import PROTOCOL,PROTOCOL_BYTES,validate,joint_region,accessory_exclusions,measure_parts,summarize,slot_proposals
from furniture_part_evidence import SINGLE_PASS_PROFILE,SINGLE_PASS_VERSION,SINGLE_PASS_PARAMETERS
from furniture_part_evidence import CACHED_GROUP_PROFILE,CACHED_GROUP_VERSION,CACHED_GROUP_PARAMETERS
from furniture_surface_support import VERSION as SURFACE_VERSION,POLICY

I=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
def detection(label,rect,score=.9):
    return {'label':label,'score':score,'box':dict(zip(('xmin','ymin','xmax','ymax'),rect))}
def fixture():
    item={'sourceObjectID':'chair','photoID':'p','photoDigest':'a'*64,'cropDigest':'b'*64,
          'sourceCategory':'chair','cropImageSize':[100,100]}
    row={**item,'status':'detected','groups':[
        {'name':name,'labels':PROTOCOL['categories']['chair'][name],'detections':[]} for name in ('category','parts','accessories')]}
    row['groups'][0]['detections']=[detection('chair',[0,0,100,100])]
    row['groups'][1]['detections']=[detection('chair seat',[0,0,50,100]),detection('chair backrest',[50,0,100,100])]
    packet={'version':1,'items':[item]}
    output={'version':PROTOCOL['version'],'protocolDigest':sha(PROTOCOL_BYTES),'provider':'LocalGroundingDINO',
        'packetDigest':sha(canonical(packet)),'modelID':PROTOCOL['modelID'],'modelRevision':PROTOCOL['modelRevision'],'observations':[row]}
    return item,row,packet,output


class FurniturePartEvidenceTests(unittest.TestCase):
    def experimental(self):
        item,row,packet,output=fixture()
        output.update(version=SINGLE_PASS_VERSION,inferenceProfile=SINGLE_PASS_PARAMETERS.copy(),networkCalls=0,
            semanticIdentityVerified=False,automaticApplicationAllowed=False,thresholdsCalibratedOnUnseenHomes=False)
        for group in row['groups']:
            for d in group['detections']:
                d.update(label=next(v for v in group['labels'] if v.removeprefix('a ').rstrip('.')==d['label']),
                         minimumContentScore=d['score'],meanContentScore=d['score'],phraseMargin=.1,
                         queryIndex=0,contentTokenIndices=[1,2])
        return packet,output

    def test_experimental_decoder_cannot_enter_default_contract(self):
        packet,output=self.experimental()
        with self.assertRaises(Failure):validate(packet,output)
        validate(packet,output,inference_profile=SINGLE_PASS_PROFILE)
        _,_,packet,legacy=fixture()
        with self.assertRaises(Failure):validate(packet,legacy,inference_profile=SINGLE_PASS_PROFILE)

    def test_separate_caption_profile_is_explicit_and_validates_multiple_rows(self):
        packet,output=self.experimental()
        output.update(version=CACHED_GROUP_VERSION,inferenceProfile=CACHED_GROUP_PARAMETERS.copy())
        second=copy.deepcopy(packet['items'][0]);second['photoID']='second';packet['items'].append(second)
        second_row=copy.deepcopy(output['observations'][0]);second_row['photoID']='second';output['observations'].append(second_row)
        output['packetDigest']=sha(canonical(packet))
        validate(packet,output,inference_profile=CACHED_GROUP_PROFILE)
        with self.assertRaises(Failure):validate(packet,output)
        with self.assertRaises(Failure):validate(packet,output,inference_profile=SINGLE_PASS_PROFILE)

    def test_experimental_profile_does_not_authorize_other_scores_labels_or_application(self):
        for mode in ('decoder','size','label','score','margin','apply','semantic','threshold','network','query','indices'):
            packet,output=self.experimental();d=output['observations'][0]['groups'][1]['detections'][0]
            if mode=='decoder':output['inferenceProfile']['decoder']='content-token-span-mean-v1'
            if mode=='size':output['inferenceProfile']['pixels']=512
            if mode=='label':d['label']='chair seat cabinet door'
            if mode=='score':d['minimumContentScore']=.1
            if mode=='margin':d['phraseMargin']=.01
            if mode=='apply':output['automaticApplicationAllowed']=True
            if mode=='semantic':output['semanticIdentityVerified']=True
            if mode=='threshold':output['thresholdsCalibratedOnUnseenHomes']=True
            if mode=='network':output['networkCalls']=1
            if mode=='query':d['queryIndex']=True
            if mode=='indices':d['contentTokenIndices']=[1,256]
            with self.assertRaises(Failure):validate(packet,output,inference_profile=SINGLE_PASS_PROFILE)

    def test_frozen_detector_inputs_labels_and_complete_rows_are_enforced(self):
        item,row,packet,output=fixture();validate(packet,output)
        for mode in ('photo','labels','model','missing','score'):
            x=copy.deepcopy(output)
            if mode=='photo':x['observations'][0]['cropDigest']='c'*64
            if mode=='labels':x['observations'][0]['groups'][0]['labels']=['a wheelchair.']
            if mode=='model':x['modelRevision']='other'
            if mode=='missing':x['observations']=[]
            if mode=='score':x['observations'][0]['groups'][0]['detections'][0]['score']=float('nan')
            with self.assertRaises(Failure):validate(packet,x)

    def test_joint_category_chooses_measured_matching_region_not_largest(self):
        item,row,_,_=fixture();left=Image.new('L',(100,100));right=left.copy()
        ImageDraw.Draw(left).rectangle((0,0,29,99),fill=255);ImageDraw.Draw(right).rectangle((40,0,99,99),fill=255)
        row['groups'][0]['detections']=[detection('chair',[0,0,30,100])]
        spatial={'candidates':[{'instanceID':i,'eligible':True,'depthSupportFraction':.9} for i in (1,2)]}
        result,mask=joint_region(item,spatial,{1:left,2:right},row)
        self.assertEqual(result['selectedInstances'],[1]);self.assertFalse(result['visibilityVerified'])
        row['groups'][0]['detections'].append(detection('chair',[40,0,100,100]))
        result,mask=joint_region(item,spatial,{1:left,2:right},row)
        self.assertEqual(result['status'],'ambiguous-category-targets');self.assertIsNone(mask)

    def test_detector_budget_requires_explicit_complete_omission_rows(self):
        item,row,packet,output=fixture();second=copy.deepcopy(item);second['photoID']='second';packet['items'].append(second)
        omitted={**second,'status':'not-evaluated-budget','groups':[]}
        output.update(maximumImages=1,packetDigest=sha(canonical(packet)));output['observations'].append(omitted)
        validate(packet,output)
        output['observations'].pop()
        with self.assertRaises(Failure):validate(packet,output)

    def test_parts_use_measured_mask_pixels_and_do_not_recolour_whole_object(self):
        item,row,_,_=fixture();image=Image.new('RGB',(100,100),'#A02010');ImageDraw.Draw(image).rectangle((50,0,99,99),fill='#2050A0')
        mask=Image.new('L',image.size,255);sampling=mask.copy();ImageDraw.Draw(sampling).rectangle((0,0,24,99),fill=0)
        points=[[x,y] for x in range(100) for y in range(0,100,4)]
        # Synthetic two-surface receipt; actual sensor unprojection is covered
        # separately, including vertical surfaces falsely labelled as seats.
        surface={**{k:item[k] for k in ('sourceObjectID','photoID','photoDigest','cropDigest','cropImageSize')},
            'version':SURFACE_VERSION,'policy':POLICY.copy(),'samples':[
                {'pixel':p,'depthPixel':p,'orientation':'horizontal' if p[0]<50 else 'vertical'} for p in points]}
        parts=measure_parts(item,row,image,mask,sampling,points,surface=surface)
        self.assertEqual([p['observedColour'] for p in parts],['#A02010','#2050A0'])
        self.assertTrue(all(not p['partIdentityVerified'] for p in parts))
        parts=measure_parts(item,row,image,mask,Image.new('L',image.size,0),points,surface=surface)
        self.assertTrue(all(p['observedColour'] is None for p in parts))
        parts=measure_parts(item,row,image,Image.new('L',image.size,0),sampling,points,surface=surface)
        self.assertTrue(all(p['observedColour'] is None and p['measuredPixelCount']==0 for p in parts))
        parts=measure_parts(item,row,image,mask,sampling,points)
        self.assertTrue(all(p['status']=='surface-evidence-unavailable' and p['observedColour'] is None for p in parts))

    def test_accessories_only_create_colour_sampling_exclusions(self):
        item,row,_,_=fixture();mask=Image.new('L',(100,100),255);before=mask.tobytes()
        row['groups'][2]['detections']=[detection('a pillow.',[10,10,30,30]),detection('pillowcase cabinet',[50,10,70,30])]
        found=accessory_exclusions(item,row,mask);self.assertEqual(len(found),1)
        self.assertEqual(found[0]['label'],'pillow');self.assertEqual(mask.tobytes(),before)

    def profile(self,same_photo=False):
        views=[]
        for n in (0,1):
            camera=I.copy();camera[12]=n*.5
            views.append({'id':'v'+str(n),'sourceObjectID':'chair','frameKey':'f'+str(n),'photoID':'p'+str(n),
                'sourcePhotoDigest':str(1 if same_photo else n+1)*64,'imageDigest':str(n+3)*64,'cameraTransform':camera})
        profile={'roomID':'room','geometryDigest':'g'*64,'objects':[{'sourceObjectID':'chair','kind':'furniture','category':'chair','observations':views}]}
        measures=[{'sourceObjectID':'chair','observationID':v['id'],'imageDigest':v['imageDigest'],
            'sourcePhotoDigest':v['sourcePhotoDigest'],'parts':[{'role':'seat','status':'observed-region-proposal',
                'observedColour':'#A02010','detectionIndex':0,
                'surfaceSupport':{'status':'orientation-supported-proposal','surfaceDigest':'e'*64}}]} for v in views]
        return profile,measures

    def test_duplicate_image_cannot_be_two_views_and_conflict_is_retained(self):
        p,m=self.profile(True);r=summarize(p,m);self.assertEqual(r['objects'][0]['roles'][0]['status'],'single-view-only')
        p,m=self.profile();m[1]['parts'][0]['observedColour']='#10D0F0';r=summarize(p,m)
        self.assertEqual(r['objects'][0]['roles'][0]['status'],'conflicting-observations')

    def test_old_part_region_cannot_be_relabelled_as_surface_supported_v2(self):
        profile,measurements=self.profile()
        measurements[0]['parts'][0].pop('surfaceSupport')
        with self.assertRaises(Failure):summarize(profile,measurements)

    def test_two_views_propose_only_registered_slots_without_pbr_or_selection(self):
        p,m=self.profile();r=summarize(p,m)
        catalog={'generic':{'categories':['chair'],'approvalScope':'general-library','revision':'v1','sha256':'a'*64,
            'partBindings':{'seat':['Seat']},'finishSlots':{'seat':['fabric']},'finishBindings':{'seat':['Seat fabric']}}}
        result=slot_proposals(p,r,canonical(catalog),sha(canonical(p)),sha(canonical(r)))
        proposal=result['objects'][0]['candidates'][0]['proposedSlots'][0]
        self.assertEqual(proposal['observedColour'],'#A02010');self.assertIsNone(proposal['materialType'])
        self.assertFalse(proposal['applicationAllowed']);self.assertEqual(result['geometryOverrides'],[])
        with self.assertRaises(Failure):slot_proposals(p,r,canonical(catalog),sha(canonical(p)),'f'*64)
        catalog['generic']['partBindings']={};catalog['generic']['finishSlots']={}
        result=slot_proposals(p,r,canonical(catalog),sha(canonical(p)),sha(canonical(r)))
        self.assertEqual(result['objects'][0]['candidates'][0]['unrepresentedObservedPartHypotheses'],['seat'])


if __name__=='__main__':unittest.main()
