"""Offline compiler integration: two unrelated measured rooms, no AI calls.

Uses generated reference pixels, never private household photos or app data.
Both the image and delivery are compiled from the exact same frozen packet.
"""
import argparse,copy,json,subprocess,sys
from pathlib import Path

REPO=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(REPO/'Service'))
from contract import canonical,sha
from scene_recipe import packet,compiler_digest,validate_scene
from scene_material_assets import prepare,image_count
from layout_render import LayoutRenderer
from test_scene_material_assets import fixture
from test_service import uid


def verify(output,binary,window_treatments=False):
    output.mkdir(parents=True,exist_ok=False)
    plan,source,photo,data=fixture();first=source['layout']['rooms'][0]
    first['plan']['openings']=[{'id':uid(),'wallID':first['plan']['vertices'][0]['id'],'kind':'window','position':.5,'width':1.2,'height':1.2,'sill':.8}]
    plan['rooms'][0].update(wallArt=[],floorFinishes=[],wallFinishes=[])
    plan['rooms'][0]['materials'].append({'id':'paint','color':'#E9E4D9','roughness':.85,'metallic':0,'texture':'none'})
    plan['rooms'][0]['wall']['material']='paint'
    second=copy.deepcopy(first);second['id']=uid();second['name']='另一户型'
    # L-shaped outline, translated away from the first room. New source IDs.
    second['plan']['vertices']=[{'id':uid(),'x':x+6,'z':z} for x,z in [(-2,-1.5),(2,-1.5),(2,.2),(.8,.2),(.8,1.5),(-2,1.5)]]
    second['plan']['openings']=[{'id':uid(),'wallID':second['plan']['vertices'][5]['id'],'kind':'window','position':.5,'width':1.2,'height':1.2,'sill':.8}]
    second['plan']['floorID']=uid()
    for item in second['sourceObjects']:item['id']=uid();item['transform'][12]+=6
    source['layout']['rooms'].append(second)
    other_photo=copy.deepcopy(photo);other_photo.update(id=uid(),roomID=second['id']);source['photos'].append(other_photo)
    other=copy.deepcopy(plan['rooms'][0]);other['roomID']=second['id']
    other['materials'][0]['color']='#557363'
    other['materials'][1]['color']='#DDD5C9'
    for key in ('wall','floor'):other[key]['referencePhotoIDs']=[other_photo['id']]
    other['objects'][0].update(roomID=second['id'],sourceID=second['sourceObjects'][0]['id'],referencePhotoIDs=[other_photo['id']])
    other['materialPatches'][0]['photoID']=other_photo['id'];plan['rooms'].append(other)
    other['wallFinishes']=[{'wallID':second['plan']['vertices'][4]['id'],'material':'leather','referencePhotoIDs':[other_photo['id']]}]
    if window_treatments:
        for i,(proposal,room,reference) in enumerate(zip(plan['rooms'],source['layout']['rooms'],source['photos'])):
            proposal['materials'].append({'id':'curtainFabric','color':['#94816C','#526B85'][i],'roughness':.9,'metallic':0,'texture':'fabric'})
            proposal['windowTreatments']=[{'openingID':room['plan']['openings'][0]['id'],'frameMaterial':'paint','glassMaterial':'paint','sillMaterial':'paint','curtainMaterial':'curtainFabric',
                'curtain':['open-long','roller'][i],'sillStyle':'thin','mullions':1-i,'referencePhotoIDs':[reference['id']]}]
    native=copy.deepcopy(source['layout'])
    for room in native['rooms']:room.update(unplacedOpenings=[],internalPassages=[])
    (output/'layout.json').write_bytes(canonical(native))
    validate_scene(plan,source)
    source['materialAssets']=prepare(plan,source,lambda _:data)
    renderer=LayoutRenderer(output/'previews',binary,timeout=600)
    preview=renderer.run(plan,source);audit=preview['manifest']
    source.update(planDigest=sha(canonical(plan)),compilerDigest=compiler_digest(),approvalID=uid(),previewDigest=sha(canonical(audit)),
        previewPresentation={'camera':audit['camera'],'cutawayWalls':audit['cutawayWalls']})
    delivery=output/'delivery';delivery.mkdir()
    input_file=output/'delivery-input.json';input_file.write_bytes(canonical({'source':source,'recipe':plan}))
    # Same constrained environment as the service preview subprocess.
    runtime=output/'runtime';runtime.mkdir();(runtime/'tmp').mkdir()
    env={'PATH':'/usr/bin:/bin','HOME':str(runtime),'TMPDIR':str(runtime/'tmp')+'/',
        'BLENDER_USER_CONFIG':str(runtime/'config'),'BLENDER_USER_SCRIPTS':str(runtime/'scripts'),'LANG':'en_US.UTF-8'}
    with (output/'delivery-blender.log').open('wb') as log:
        subprocess.run([str(binary),'--background','--factory-startup','--disable-autoexec','--python-exit-code','1','--python',str(REPO/'Scripts/Blender/compile-home.py'),'--',str(input_file),str(delivery)],
            stdin=subprocess.DEVNULL,stdout=log,stderr=log,env=env,check=True,timeout=600)
    result=json.loads((delivery/'manifest.json').read_bytes())
    for key in ('camera','cutawayWalls','photoMaterials','wallFinishes','rooms','wallCells','objects','windowAppearance'):
        assert result[key]==audit[key],key+' differs between preview and delivery'
    assert result['packedImages']==image_count(plan,source)
    from opening_appearance import window_records,roles
    treatments=window_records(plan,source)
    assert len(result['windowFixtures'])==10+sum(len(roles(r))-5 for r in treatments)
    # Render images must also agree, not just their source metadata.
    from PIL import Image,ImageChops,ImageStat
    with Image.open(preview['directory']/'result/preview.png') as a,Image.open(delivery/'preview.png') as b:
        diff=ImageStat.Stat(ImageChops.difference(a.convert('RGB'),b.convert('RGB')))
        mean=sum(diff.mean)/3
    assert mean<1.0,('presentation pixels differ',mean)
    report={'offlineOnly':True,'providerCalls':0,'privatePhotos':0,'rooms':2,'distinctLayouts':True,'photoMaterials':len(source['materialAssets']),
        'windows':2,'windowTreatments':len(treatments),'sameFrozenAppearanceAndCamera':True,'pixelMeanAbsoluteDifference':mean,'geometryObjects':result['geometryObjects'],'triangles':result['triangles'],
        'packedImages':result['packedImages'],'preview':str(preview['directory']/'result/preview.png'),'model':str(delivery/'model.usdz'),
        'visualQualityAccepted':False,'freshScanAIEndToEndAccepted':False}
    (output/'verification.json').write_bytes(canonical(report));print(json.dumps(report,ensure_ascii=False,indent=2))


if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('--output',required=True,type=Path);parser.add_argument('--blender',required=True,type=Path)
    parser.add_argument('--window-treatments',action='store_true')
    args=parser.parse_args();verify(args.output.resolve(),args.blender.resolve(),args.window_treatments)
