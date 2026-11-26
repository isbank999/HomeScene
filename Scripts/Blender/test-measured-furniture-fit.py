"""Reproject candidate meshes through retained measured cameras, offline.

Uses the existing bounded assembler. Results describe spatial fit under that
fitting policy. Segmented silhouettes and unknown asset front axes are limits.
"""
import hashlib
import json
import math
from pathlib import Path
import sys

import bpy
from bpy_extras.object_utils import world_to_camera_view
from mathutils import Matrix, Vector
from mathutils.bvhtree import BVHTree

sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Service'))
sys.path.insert(0,str(Path(__file__).resolve().parent))
from photo_depth_evidence import inspect
from contract import canonical, sha
from photo_surfaces import project, ray, displayed, camera_values
from bounded_asset import replace_furniture


WORLD = Matrix(((1,0,0,0),(0,0,-1,0),(0,1,0,0),(0,0,0,1)))


def camera(scene, photo):
    transform,intrinsics,_=camera_values(photo)
    matrix=Matrix(tuple(tuple(transform[c*4+r] for c in range(4)) for r in range(4)))
    data=bpy.data.cameras.new('Measured camera')
    obj=bpy.data.objects.new(data.name,data);scene.collection.objects.link(obj)
    obj.matrix_world=WORLD@matrix
    width,height=photo['width'],photo['height'];fx,fy=intrinsics[0],intrinsics[4]
    data.type='PERSP';data.sensor_fit='HORIZONTAL';data.sensor_width=36
    data.lens=fx*36/width
    data.shift_x=(width/2-intrinsics[6])/width
    data.shift_y=(intrinsics[7]-height/2)*(fx/fy)/width
    scene.render.pixel_aspect_x=1;scene.render.pixel_aspect_y=fx/fy
    scale=480/max(width,height)
    scene.render.resolution_x=round(width*scale);scene.render.resolution_y=round(height*scale)
    scene.render.resolution_percentage=100;scene.camera=obj
    bpy.context.view_layer.update()
    return obj


def measured_depth(photo, uv, depth):
    width,height,values=depth
    u,v=displayed(uv,(360-photo['pose']['displayRotation'])%360)
    x,y=int(u*width),int(v*height);samples=[]
    for dx,dy in ((0,0),(-1,0),(1,0),(0,-1),(0,1)):
        if not (0<=x+dx<width and 0<=y+dy<height):return None
        value=values[(y+dy)*width+x+dx]
        if not value:return None
        samples.append(value/1000)
    if max(samples)-min(samples)>2*max(.035,samples[0]*.015):return None
    return samples[0]


def run(source_path, region_path, packet_path, mask_folder, library, output, yaws=(0,), include_weak=False):
    source=json.loads(source_path.read_bytes());regions=json.loads(region_path.read_bytes())
    if regions['sourceDigest']!=sha(canonical(source)):raise ValueError('Region source differs')
    packet=json.loads(packet_path.read_bytes());masks=json.loads((mask_folder/'observations.json').read_bytes())
    if masks['packetDigest']!=hashlib.sha256(packet_path.read_bytes()).hexdigest():raise ValueError('Mask input differs')
    catalog=json.loads((library/'bounded-catalog-v1.json').read_bytes())
    output.mkdir(parents=True,exist_ok=False);records=[]
    for region in regions['observations']:
        if region['status']!='proposed-region' and not (include_weak and region['status']=='insufficient-measured-support'):continue
        oid,pid=region['sourceObjectID'],region['photoID']
        photo=next(p for p in source['photos'] if p['id']==pid)
        room=next(r for r in source['layout']['rooms'] if r['id']==photo['roomID'])
        item=next(o for o in room['sourceObjects'] if o['id']==oid)
        proposal=next(v for v in packet['items'] if v['sourceObjectID']==oid and v['photoID']==pid)
        observed=next(v for v in masks['observations'] if v['sourceObjectID']==oid and v['photoID']==pid)
        instance=region['selectedInstance']
        if instance is None:
            exported=[v['id'] for v in observed['instances'] if v['status']=='exported']
            if len(exported)!=1:continue
            instance=exported[0]
        label=observed['mask'];raw=(mask_folder/label['file']).read_bytes()
        if hashlib.sha256(raw).hexdigest()!=label['digest'] or len(raw)!=label['width']*label['height']:raise ValueError('Mask bytes differ')
        receipt,depth=inspect(photo,source['layout'])
        if receipt['status']!='validated-transport':raise ValueError('Depth transport unavailable')
        for asset_id,asset in sorted(catalog.items()):
            if item['category'] not in asset['categories']:continue
            for yaw in yaws:
                bpy.ops.wm.read_factory_settings(use_empty=True)
                scene=bpy.context.scene
                anchor=bpy.data.objects.new('Source furniture anchor',None);scene.collection.objects.link(anchor)
                anchor['sourceObjectID']=oid;t=item['transform'];dims=item['dimensions']
                anchor.matrix_world=Matrix(((t[0],-t[8],t[4],t[12]),(-t[2],t[10],-t[6],-t[14]),
                    (t[1],-t[9],t[5],t[13]),(0,0,0,1)))
                assembly=replace_furniture(anchor,library/'Models'/(asset['sha256']+'.glb'),
                    dimensions_xyz=[dims[0],dims[2],dims[1]],yaw_radians=asset['fitPolicy'].get('assetYawRadians',0)+math.radians(yaw),
                    expected_sha256=asset['sha256'],source_object_id=oid)
                cam=camera(scene,photo)
                errors=[]
                for x in (-.5,0,.5):
                    for y in (-.5,0,.5):
                        world=[t[12]+t[0]*dims[0]*x+t[4]*dims[1]*y,t[13]+t[1]*dims[0]*x+t[5]*dims[1]*y,t[14]+t[2]*dims[0]*x+t[6]*dims[1]*y]
                        uv=project(photo,world)
                        ndc=world_to_camera_view(scene,cam,WORLD@Vector((*world,1)))
                        if uv is None or ndc.z<=0:continue
                        actual=displayed((ndc.x,1-ndc.y),photo['pose']['displayRotation'])
                        errors.append(math.dist(uv,actual)*max(photo['width'],photo['height']))
                if not errors or max(errors)>1:raise ValueError(f'Camera projection mismatch: {errors}')
                vertices=[];faces=[]
                for obj in anchor.children_recursive:
                    if obj.type!='MESH':continue
                    start=len(vertices);vertices.extend(obj.matrix_world@v.co for v in obj.data.vertices)
                    faces.extend([start+i for i in p.vertices] for p in obj.data.polygons)
                tree=BVHTree.FromPolygons(vertices,faces)
                rect=proposal['uprightCropRect'];size=proposal['uprightImageSize']
                union=intersection=observed_pixels=predicted_pixels=0;differences=[]
                bands={name:[] for name in ('upper','middle','lower')}
                band_masks={name:{'union':0,'intersection':0,'observed':0,'predicted':0} for name in bands}
                valid_observed_depth=depth_explained=0
                for y in range(40):
                    for x in range(40):
                        u,v=(x+.5)/40,(y+.5)/40
                        uv=[(rect[0]+u*(rect[2]-rect[0]))/size[0],(rect[1]+v*(rect[3]-rect[1]))/size[1]]
                        foreground=raw[min(label['height']-1,int(v*label['height']))*label['width']+min(label['width']-1,int(u*label['width']))]==instance
                        origin,direction=ray(photo,uv)
                        hit,_,_,distance=tree.ray_cast((WORLD@Vector((*origin,1))).xyz,(WORLD@Vector((*direction,0))).xyz,12)
                        predicted=hit is not None
                        band='upper' if v<1/3 else 'lower' if v>2/3 else 'middle'
                        count=band_masks[band]
                        count['union']+=foreground or predicted;count['intersection']+=foreground and predicted
                        count['observed']+=foreground;count['predicted']+=predicted
                        union+=foreground or predicted;intersection+=foreground and predicted
                        observed_pixels+=foreground;predicted_pixels+=predicted
                        if not foreground:continue
                        observed_depth=measured_depth(photo,uv,depth)
                        if observed_depth is None:continue
                        valid_observed_depth+=1
                        if not predicted:continue
                        axial=-sum(direction[i]*photo['pose']['transform'][8+i] for i in range(3))
                        difference=abs(distance*axial-observed_depth);differences.append(difference)
                        depth_explained+=difference<=.10
                        bands[band].append(difference)
                filename=f'{len(records):02d}-{asset_id}.png'
                scene.render.engine='CYCLES';scene.cycles.device='CPU';scene.cycles.samples=4
                scene.render.threads_mode='FIXED';scene.render.threads=2
                scene.render.film_transparent=True;scene.render.image_settings.file_format='PNG';scene.render.image_settings.color_mode='RGBA'
                scene.world=bpy.data.worlds.new('Diagnostic ambient');scene.world.use_nodes=True
                scene.world.node_tree.nodes['Background'].inputs['Strength'].default_value=.8
                scene.render.filepath=str(output/filename);bpy.ops.render.render(write_still=True)
                records.append({'sourceObjectID':oid,'photoID':pid,'assetID':asset_id,'render':filename,
                    'assetSHA256':asset['sha256'],'projectionMaxErrorPixels':max(errors),'fit':assembly,
                    'silhouetteIoU':intersection/union if union else None,'observedMaskSamples':observed_pixels,
                    'observedSilhouetteMatchedFraction':intersection/observed_pixels if observed_pixels else None,
                    'validObservedDepthSamples':valid_observed_depth,
                    'observedDepthExplainedWithin10cm':depth_explained/valid_observed_depth if valid_observed_depth else None,
                    'candidateSamples':predicted_pixels,'depthSamples':len(differences),
                    'meanDepthErrorMeters':sum(differences)/len(differences) if differences else None,
                    'imageBands':{k:{'samples':len(v),'meanDepthErrorMeters':sum(v)/len(v) if v else None,
                        'silhouette':band_masks[k],'silhouetteIoU':band_masks[k]['intersection']/band_masks[k]['union'] if band_masks[k]['union'] else None} for k,v in bands.items()},
                    'localYawDegrees':yaw,'sourceRegionStatus':region['status'],
                    'maskAssociation':('spatially-supported' if region['status']=='proposed-region' else 'single-instance-exploratory'),
                    'anchorWorldMatrix':[list(row) for row in anchor.matrix_world],
                    'assetFrontAxisVerified':False,'identityVerified':False,'automaticAdoption':False})
                (output/'results.json').write_text(json.dumps(records,indent=2))
    print('MEASURED_FIT_DONE',len(records),flush=True)


if __name__=='__main__':
    args=sys.argv[sys.argv.index('--')+1:]
    if args==['--self-test']:
        errors=[]
        for rotation in (0,90,180,270):
            bpy.ops.wm.read_factory_settings(use_empty=True)
            photo={'width':640,'height':480,'pose':{'displayRotation':rotation,
                'transform':[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1],
                'intrinsics':[420,0,0,0,380,0,310,228,1]}}
            cam=camera(bpy.context.scene,photo)
            for x in (-.4,0,.4):
                for y in (-.3,0,.3):
                    point=(x,y,-2)
                    expected=project(photo,point)
                    ndc=world_to_camera_view(bpy.context.scene,cam,WORLD@Vector((*point,1)))
                    actual=displayed((ndc.x,1-ndc.y),rotation)
                    errors.append(math.dist(expected,actual)*640)
        if max(errors)>1:raise ValueError('Synthetic camera conversion failed')
        print('CAMERA_TEST',json.dumps({'points':len(errors),'maxErrorPixels':max(errors)}))
    else:
        import argparse
        parser=argparse.ArgumentParser()
        for name in ('source','regions','packet','masks','library','output'):
            parser.add_argument(name,type=Path)
        parser.add_argument('--yaws',default='0')
        parser.add_argument('--include-weak',action='store_true')
        values=parser.parse_args(args)
        yaws=tuple(float(value) for value in values.yaws.split(','))
        if not yaws or len(yaws)>4 or any(value not in (0,180) for value in yaws):
            raise ValueError('Only footprint-preserving front/back hypotheses are supported')
        run(values.source.resolve(),values.regions.resolve(),values.packet.resolve(),values.masks.resolve(),
            values.library.resolve(),values.output.resolve(),yaws=yaws,include_weak=values.include_weak)
