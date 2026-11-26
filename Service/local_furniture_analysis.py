"""Optional local development worker for ordinary uploaded-photo jobs.

The Engine boundary is portable. Apple Vision is one replaceable development
segmentation adapter, not a requirement that product users keep a Mac running.
No child path or executable can be supplied by a client/model response.
"""
import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path
from contract import Failure,canonical,identity,require,sha

VERSION='job-local-furniture-analysis-v1'
KEYS={'python':'HOMESCENE_LOCAL_ANALYSIS_PYTHON','segmenter':'HOMESCENE_FOREGROUND_BINARY',
      'views':'HOMESCENE_FURNITURE_VIEWS','library':'HOMESCENE_FURNITURE_LIBRARY',
      'model':'HOMESCENE_CLIP_MODEL','detector':'HOMESCENE_FURNITURE_PART_DETECTOR'}


def run_process(command,log_path,current,timeout=240,own_group=True):
    # Keep provider credentials out of local inference child environments.
    env={k:v for k,v in os.environ.items() if k in ('PATH','HOME','TMPDIR','LANG','LC_ALL')}
    env.update(HF_HUB_OFFLINE='1',TRANSFORMERS_OFFLINE='1',HF_HUB_DISABLE_TELEMETRY='1',PYTHONUNBUFFERED='1')
    started=time.monotonic()
    with open(log_path,'wb') as log:
        process=subprocess.Popen(command,stdout=log,stderr=subprocess.STDOUT,env=env,start_new_session=own_group)
        try:
            while process.poll() is None:
                require(current(),'本地分析已停止。')
                require(time.monotonic()-started<timeout,'本地分析超时，原资料保留。')
                time.sleep(.2)
            require(process.returncode==0,'本地材质分析未完成；未调用外部 AI，原资料保留。')
        finally:
            # Also clean surviving descendants if the worker exits early.
            if own_group:
                try:os.killpg(process.pid,signal.SIGTERM)
                except ProcessLookupError:pass
            elif process.poll() is None:process.terminate()
            if process.poll() is None:
                try:process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    if own_group:
                        try:os.killpg(process.pid,signal.SIGKILL)
                        except ProcessLookupError:pass
                    else:process.kill()
                    process.wait()
            if own_group:
                # A descendant can ignore TERM even after its parent exits.
                try:os.killpg(process.pid,signal.SIGKILL)
                except ProcessLookupError:pass


class LocalFurnitureAnalysis:
    def __init__(self,settings):self.settings=dict(settings)
    @classmethod
    def from_environment(cls,env):
        return cls({k:env.get(v,'') for k,v in KEYS.items()}) if env.get('HOMESCENE_LOCAL_FURNITURE_ANALYSIS')=='1' else None
    def capability(self):
        missing=[name for name,value in self.settings.items() if (name!='detector' or value) and (not value or not Path(value).exists())]
        return {'version':VERSION,'configured':not missing,'missingComponents':missing,
                'partDetectorConfigured':bool(self.settings.get('detector')),
                'providerRequests':0,'automaticSelectionEnabled':False,'adapter':'local-development-apple-vision'}
    def fingerprint(self):
        files={}
        for name in ('local_furniture_analysis.py','local_clip_features.py','job_material_evidence.py',
                     'material_asset_matching.py','room_material_evidence.py','furniture_photo_evidence.py',
                     'furniture_photo_quality.py','furniture_foreground_evidence.py','furniture_colour_regions.py',
                     'photo_depth_evidence.py','photo_alignment.py','photo_materials.py','photo_surfaces.py',
                     'floor_photometry.py','contract.py','furniture_part_evidence.py','furniture_part_protocol.json',
                     'local_furniture_parts.mjs','asset_part_slots.py','furniture_reference_context.py','furniture_surface_support.py'):
            files[name]=sha(Path(__file__).with_name(name).read_bytes())
        for key,suffix in [('library','bounded-catalog-v1.json'),('views','index.json'),('model','download-receipt.json')]:
            if self.settings.get(key):
                path=Path(self.settings[key])/suffix
                if path.is_file():files[key]=sha(path.read_bytes())
        if self.settings.get('segmenter') and Path(self.settings['segmenter']).is_file():
            files['segmenter']=sha(Path(self.settings['segmenter']).read_bytes())
        if self.settings.get('detector') and Path(self.settings['detector']).is_file():
            files['detector']=sha(Path(self.settings['detector']).read_bytes())
        return sha(canonical({'version':VERSION,'settings':self.settings,'files':files}))
    def run(self,source,photo_folder,folder,current=lambda:True):
        require(self.capability()['configured'],'本地分析组件尚未配置；没有上传照片或调用外部 AI。')
        folder=Path(folder).resolve();folder.mkdir(parents=True,exist_ok=False)
        data={'version':VERSION,'source':source,'photos':str(Path(photo_folder).resolve()),'settings':self.settings}
        (folder/'request.json').write_bytes(canonical(data))
        run_process([self.settings['python'],str(Path(__file__).resolve()),'--run',str(folder)],folder/'worker.log',current,
                    timeout=720 if self.settings.get('detector') else 480)
        raw=(folder/'summary.json').read_bytes();require(0<len(raw)<=4_000_000);return json.loads(raw)


def child(folder):
    """Runs only from the server-created request, not HTTP JSON executables."""
    from job_material_evidence import prepare,consume,save
    from furniture_asset_retrieval import shortlist_standard_recipes
    from material_asset_matching import build,rank
    from local_clip_features import compare
    folder=Path(folder).resolve();request=json.loads((folder/'request.json').read_bytes())
    require(request['version']==VERSION);source=request['source'];settings=request['settings'];started=time.monotonic()
    photo_folder=Path(request['photos']).resolve()
    def read_photo(photo):
        path=photo_folder/(identity(photo['id'])+'.jpg');require(path.is_file() and not path.is_symlink())
        data=path.read_bytes();require(sha(data)==photo['digest']);return data
    evidence_folder=folder/'evidence';packet=prepare(source,read_photo,evidence_folder)
    if packet['items']:
        run_process([settings['segmenter'],str(evidence_folder/'segmentation-input.json'),str(folder/'segmentation')],folder/'segmentation.log',lambda:True,timeout=180,own_group=False)
        segmentation=json.loads((folder/'segmentation/observations.json').read_bytes())
    else:
        segmentation={'packetDigest':sha(canonical(packet)),'reportDigest':packet['reportDigest'],
            'provider':'AppleVisionForeground','requestRevision':1,'observations':[],'networkCalls':0}
    def read_segment(record):
        path=folder/'segmentation'/record['file'];require(path.is_file() and not path.is_symlink() and path.resolve().parent==folder/'segmentation')
        require(0<path.stat().st_size<=8_000_000);return path.read_bytes()
    detections=None
    if settings.get('detector') and packet['items']:
        run_process([settings['detector'],str(evidence_folder/'segmentation-input.json'),str(folder/'part-detections.json')],
                    folder/'part-detection.log',lambda:True,timeout=600,own_group=False)
        detections=json.loads((folder/'part-detections.json').read_bytes())
    result=consume(source,packet,segmentation,read_segment,read_photo,evidence_folder,detections=detections)
    library=Path(settings['library']).resolve();views=Path(settings['views']).resolve()
    catalog=(library/'bounded-catalog-v1.json').read_bytes();index=json.loads((views/'index.json').read_bytes())
    save(folder/'catalog.json',catalog);save(folder/'asset-views-index.json',canonical(index))
    shortlist=shortlist_standard_recipes(source,library);save(folder/'standard-furniture-candidates.json',canonical(shortlist))
    asset_index=json.loads((evidence_folder/'asset-index.json').read_bytes())
    def read_asset(value):
        path=(evidence_folder/asset_index[value]['path']).resolve();require(path.is_relative_to(evidence_folder))
        data=path.read_bytes();require(sha(data)==value);return data
    def read_view(record):
        path=(views/record['file']).resolve();require(path.is_relative_to(views));return path.read_bytes()
    def read_model(value):
        path=library/'Models'/(value+'.glb');require(not path.is_symlink());return path.read_bytes()
    from furniture_part_evidence import slot_proposals
    matching=[];profiles=[];images={};proposals={}
    for record in result['profiles']:
        if not record['profileDigest']:continue
        profile=json.loads((evidence_folder/record['path']).read_bytes());profiles.append((record,profile))
        parts=json.loads((evidence_folder/record['partsPath']).read_bytes())
        proposed=slot_proposals(profile,parts,catalog,record['profileDigest'],record['partsDigest'])
        proposals[record['roomID']]=proposed
        save(folder/'matching'/(record['roomID']+'-slot-proposals.json'),canonical(proposed))
        p,resources=build(profile,profile['sourceGeometry'],record['profileDigest'],read_asset,catalog,index,read_view,read_model)
        matching.append(p);images.update(resources)
        save(folder/'matching'/(record['roomID']+'-input.json'),canonical(p))
    for value,data in images.items():save(folder/'matching/images'/(value+'.png'),data)
    ranked=[];feature_stats={'images':0,'seconds':0,'providerRequests':0,'performed':False}
    if any(p['queries'] for p in matching):
        features,feature_stats=compare(matching,images.__getitem__,settings['model']);feature_stats['performed']=True
        for (record,profile),p,f in zip(profiles,matching,features):
            r=rank(profile,profile['sourceGeometry'],record['profileDigest'],catalog,p,f,sha(canonical(p)))
            proposed={o['sourceObjectID']:o for o in proposals[record['roomID']]['objects']}
            for obj in r['objects']:
                by_asset={c['assetID']:c for c in proposed[obj['sourceObjectID']]['candidates']}
                for candidate in obj['candidates']:
                    evidence=by_asset[candidate['assetID']]
                    candidate['partColourSlotProposals']=evidence['proposedSlots']
                    candidate['unrepresentedObservedPartHypotheses']=evidence['unrepresentedObservedPartHypotheses']
            save(folder/'matching'/(record['roomID']+'-features.json'),canonical(f))
            save(folder/'matching'/(record['roomID']+'-ranking.json'),canonical(r));ranked.append(r)
    objects=[obj for r in ranked for obj in r['objects']]
    summary={'version':VERSION,'inputDigest':source['inputDigest'],'layoutDigest':sha(canonical(source['layout'])),
        'photosDigest':sha(canonical(source['photos'])),'catalogDigest':sha(catalog),
        'source':'ordinary-uploaded-photo-contract','evidence':result,
        'furnitureCount':shortlist['furnitureCount'],'categoryCoverageCount':shortlist['categoryCoverageCount'],
        'visualCandidateObjectCount':sum(any(c['meanForegroundShapeDistance'] is not None for c in o['candidates']) for o in objects),
        'partDetectorUsed':detections is not None,
        'candidateSlotProposalCount':sum(len(c['proposedSlots']) for report in proposals.values() for o in report['objects'] for c in o['candidates']),
        'status':'candidates-only' if objects else 'evidence-insufficient','selectedAssetCount':0,
        'automaticSelectionEnabled':False,'materialApplicationAllowed':False,'geometryOverrides':[],
        'providerRequests':0,'featureStats':feature_stats,'seconds':time.monotonic()-started,
        'artifactDigests':{str(p.relative_to(folder)):sha(p.read_bytes()) for p in folder.rglob('*.json') if p.name not in ('request.json','summary.json')}}
    save(folder/'summary.json',canonical(summary))


if __name__=='__main__':
    require(len(sys.argv)==3 and sys.argv[1]=='--run');child(sys.argv[2])
