#!/usr/bin/env python3
"""Developer single-request miniature scene/asset pilot. Setup never generates.

Prepare/freeze -> explicit human consent for that request -> submit once -> GET
poll/download -> source-bound independent review. No user-home adoption.
"""
import argparse,io,json,subprocess,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1];sys.path.insert(0,str(ROOT/'Service'))
from contract import Failure,canonical,require,sha
from photo_materials import display_image
from tripo_asset import prepare,submit,poll,download,TripoAssetClient
from generated_asset import study_packet
from PIL import Image,ImageOps


def credential():
    # Secret is captured in this process only, never printed or put in argv.
    result=subprocess.run(['/usr/bin/security','find-generic-password','-s','com.homescene.generator.tripo','-a','developer-pilot','-w'],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
    if result.returncode:raise Failure('asset_not_configured','三维服务尚未配置本机密钥；没有上传或生成。')
    key=result.stdout.decode().strip();require(key and len(key)<=4096);return key


def main():
    parser=argparse.ArgumentParser(description=__doc__);sub=parser.add_subparsers(dest='command',required=True)
    p=sub.add_parser('prepare');p.add_argument('--source',type=Path,required=True);p.add_argument('--room',required=True);p.add_argument('--object',required=True);p.add_argument('--photo-id');p.add_argument('--photo-file',type=Path);p.add_argument('--photo-directory',type=Path);p.add_argument('--out',type=Path,required=True);p.add_argument('--reference-helper',type=Path);p.add_argument('--reference-cache',type=Path)
    p=sub.add_parser('prepare-scene');p.add_argument('--source',type=Path,required=True);p.add_argument('--scope',choices=('room','home'),required=True);p.add_argument('--room');p.add_argument('--preview-image',type=Path,required=True);p.add_argument('--reference-kind',choices=('room-miniature','home-miniature','corner-study'),required=True);p.add_argument('--out',type=Path,required=True)
    p=sub.add_parser('submit');p.add_argument('--pilot',type=Path,required=True);p.add_argument('--consent',type=Path,required=True)
    for name in ('status','poll','download'):
        p=sub.add_parser(name);p.add_argument('--pilot',type=Path,required=True)
    p=sub.add_parser('prepare-review');p.add_argument('--pilot',type=Path,required=True);p.add_argument('--yaw',type=float,default=0);p.add_argument('--out',type=Path,required=True)
    args=parser.parse_args()
    if args.command=='prepare-scene':
        from miniature_scene import scene_context
        from engine import atomic
        source=json.loads(args.source.read_bytes());source=source.get('source',source)
        context=scene_context(source,scope=args.scope,room_id=args.room,reference_kind=args.reference_kind)
        raw=args.preview_image.read_bytes();require(0<len(raw)<=20_000_000)
        with Image.open(io.BytesIO(raw)) as original:
            require(original.format in ('PNG','JPEG') and 256<=min(original.size) and max(original.size)<=6000)
            image=ImageOps.exif_transpose(original).convert('RGBA' if original.mode=='RGBA' or 'transparency' in original.info else 'RGB')
            image.thumbnail((2048,2048),Image.Resampling.LANCZOS)
            b=io.BytesIO();image.save(b,format='PNG')
        spec=prepare(args.out,b.getvalue(),room_id=args.room,source_id=args.room if args.scope=='room' else context['layoutID'],source_digest=source['inputDigest'],scope='developer-'+args.scope+'-scene-pilot')
        spec.update(sceneContext=context,sourceSnapshotDigest=context['sourceSnapshotDigest'],sourcePreviewDigest=sha(raw),
                    generationUnit=args.scope,referenceKind=args.reference_kind,requiresSeparateFurnitureMeshes=False,
                    referencePreparation='entire miniature scene; orientation normalized, metadata stripped; no furniture cropping')
        atomic(args.out/'request.json',canonical(spec));atomic(args.out/'source.json',canonical(source))
        print(json.dumps({'prepared':True,'generationUnit':args.scope,'roomIDs':context['roomIDs'],'completeRoomReference':context['completeRoomReference'],'uploaded':False,'generationCalls':0,'listedCredits':spec['listedCredits'],'listedUSD':spec['listedUSD'],'requestDigest':sha(canonical(spec))},ensure_ascii=False));return
    if args.command=='prepare':
        source=json.loads(args.source.read_bytes());source=source.get('source',source)
        room=next((r for r in source['layout']['rooms'] if r['id']==args.room),None)
        require(room is not None and any(i['id']==args.object and i['kind']=='furniture' for i in room['sourceObjects']))
        item=next(i for i in room['sourceObjects'] if i['id']==args.object)
        collection=None;candidate=None;prepared_reference=None
        if args.photo_directory:
            require(args.photo_id is None and args.photo_file is None and args.reference_helper is not None)
            from object_reference import LocalReferencePreparer,collect
            preparer=LocalReferencePreparer(args.reference_cache or args.out.parent/'reference-cache',args.reference_helper)
            collection=collect(source,args.room,args.object,lambda p:(args.photo_directory/(p['id']+'.jpg')).read_bytes(),preparer)
            best=collection['references'][0];candidate=best['receipt'];args.photo_id=collection['preferredPhotoID']
            args.photo_file=args.photo_directory/(args.photo_id+'.jpg');prepared_reference=(Path(best['directory'])/'context.jpg').read_bytes()
        require(args.photo_id is not None and args.photo_file is not None,'请提供已有参考照片，或使用本机自动选择；不会自动上传。')
        photo=next((p for p in source['photos'] if p['id']==args.photo_id and p['roomID']==args.room),None);require(photo is not None)
        # Preserve the reference's actual upright view, strip metadata. No AI
        # cropping, painting, hidden-side invention or isolated-mask assertion.
        image=display_image(photo,args.photo_file.read_bytes());image.thumbnail((2048,2048),Image.Resampling.LANCZOS)
        b=io.BytesIO();image.save(b,format='JPEG',quality=95)
        # Validate the source object before creating a pilot or uploading data.
        reference=prepared_reference or b.getvalue()
        if args.reference_helper and prepared_reference is None:
            from object_reference import LocalReferencePreparer
            folder,candidate=LocalReferencePreparer(args.reference_cache or args.out.parent/'reference-cache',args.reference_helper).prepare(photo,args.photo_file.read_bytes(),item['category'])
            reference=(folder/'context.jpg').read_bytes()
        spec=prepare(args.out,reference,room_id=args.room,source_id=args.object,source_digest=source['inputDigest'])
        spec.update(sourcePhotoID=photo['id'],sourcePhotoDigest=photo['digest'],sourceSnapshotDigest=sha(canonical(source)),referencePreparation='upright existing photo, EXIF stripped; background still present')
        if candidate:spec['localReferencePreparation']=candidate
        if collection:spec['localCollection']={k:collection[k] for k in ('version','inputDigest','roomID','sourceID','category','similarScannedObjectCount','preferredPhotoID','objectIdentityVerified','canAutoSubmitGeneration')}
        from engine import atomic
        atomic(args.out/'request.json',canonical(spec));atomic(args.out/'source.json',canonical(source))
        if collection:atomic(args.out/'reference-collection.json',canonical(collection))
        print(json.dumps({'prepared':True,'uploaded':False,'generationCalls':0,'requestDigest':sha(canonical(spec)),'estimatedUSD':spec['listedUSD'],'listedCredits':spec['listedCredits'],'needsBackgroundPreparationReview':True},ensure_ascii=False));return
    if args.command=='submit':
        # No code path manufactures consent; only an existing exact request
        # authorization, recorded after a human reply, can reach this branch.
        consent=json.loads(args.consent.read_bytes());state=submit(args.pilot,TripoAssetClient(credential()),consent)
        print(json.dumps({k:v for k,v in state.items() if k!='fileToken'},ensure_ascii=False));return
    if args.command=='status':
        state=json.loads((args.pilot/'state.json').read_bytes());print(json.dumps({k:v for k,v in state.items() if k!='fileToken'},ensure_ascii=False));return
    if args.command=='poll':print(json.dumps(poll(args.pilot,TripoAssetClient(credential())),ensure_ascii=False));return
    if args.command=='download':print(json.dumps(download(args.pilot),ensure_ascii=False));return
    if args.command=='prepare-review':
        from engine import atomic
        spec=json.loads((args.pilot/'request.json').read_bytes());source=json.loads((args.pilot/'source.json').read_bytes());data=(args.pilot/'asset.glb').read_bytes()
        receipt=json.loads((args.pilot/'asset-receipt.json').read_bytes());require(receipt['digest']==sha(data) and spec['inputDigest']==source['inputDigest'])
        state=json.loads((args.pilot/'state.json').read_bytes())
        require(sha(canonical(source))==spec['sourceSnapshotDigest'] and receipt['taskID']==state['taskID'],'三维来源快照或服务任务已变化。')
        if spec.get('generationUnit') in ('room','home'):
            from miniature_scene import study_packet as scene_packet
            packet=scene_packet(source,spec['sceneContext'],data,canonical_yaw=args.yaw)
        else:packet=study_packet(source,spec['roomID'],spec['sourceID'],data,canonical_yaw=args.yaw)
        packet['sourceKind']='provider-generated-unverified'
        args.out.mkdir(parents=True,exist_ok=False);atomic(args.out/'asset.glb',data);atomic(args.out/'placement.json',canonical(packet))
        print('Independent review input prepared; no home adopted or changed.')

if __name__=='__main__':
    try:main()
    except Failure as error:
        print(json.dumps({'error':error.code,'message':error.message,'diagnostics':error.diagnostics},ensure_ascii=False));sys.exit(1)
