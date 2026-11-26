"""Cross-view category corroboration, never physical visibility/instance proof."""
import math
from contract import require, canonical, sha, digest as valid_digest
from furniture_photo_quality import view_distance

VERSION='furniture-category-corroboration-v1'
# Explicit taxonomy adapter, not arbitrary substrings (e.g. chair != wheelchair).
LABELS={'chair':{'chair','armchair','office_chair'},'table':{'table','desk','dining_table'},
        'storage':{'cabinet','cupboard','wardrobe','dresser','bookcase'},
        'bed':{'bed'},'sink':{'sink','washbasin'},'toilet':{'toilet'}}


def summarize(source, report, packet, observed):
    require(report['layoutDigest']==sha(canonical(source['layout']))
            and report['photosDigest']==sha(canonical(source['photos'])))
    digest=sha(canonical(report))
    require(packet['reportDigest']==observed['reportDigest']==digest)
    require(observed['provider']=='AppleVision' and observed['requestRevision']==2)
    expected={(i['sourceObjectID'],i['photoID']):i for i in packet['items']}
    require(len(expected)==len(packet['items']))
    allowed={(o['sourceObjectID'],v['photoID']) for o in report['objects'] for v in o['referenceProposal']['selected']}
    require(set(expected)==allowed)
    photos={p['id']:p for p in source['photos']}
    objects={o['id']:o for r in source['layout']['rooms'] for o in r['sourceObjects']}
    for obj in report['objects']:
        ids=[v['photoID'] for v in obj['referenceProposal']['selected']]
        require(len(ids)<=3 and len(set(ids))==len(ids))
        for i,a in enumerate(ids):
            for b in ids[i+1:]:
                distance,angle=view_distance(photos[a],photos[b],objects[obj['sourceObjectID']])
                require(photos[a]['digest']!=photos[b]['digest'] and distance>=.25 and angle>=15)
    rows={}
    for observation in observed['observations']:
        key=(observation['sourceObjectID'],observation['photoID']);require(key in expected and key not in rows)
        item=expected[key]
        require(valid_digest(item['cropDigest']) and observation['status'] in ('classified','unavailable'))
        require(observation['photoDigest']==item['photoDigest']==photos[key[1]]['digest']
                and observation['cropDigest']==item['cropDigest'])
        labels=observation['labels'];require(isinstance(labels,list) and len(labels)<=30)
        require(all(isinstance(v['identifier'],str) and type(v['confidence']) in (float,int)
                    and math.isfinite(v['confidence']) and 0<=v['confidence']<=1 for v in labels))
        require(len({v['identifier'] for v in labels})==len(labels))
        category=objects[key[0]]['category']
        scores={c:max((v['confidence'] for v in labels if v['identifier'] in names),default=0) for c,names in LABELS.items()}
        target=scores.get(category,0);other=max((s for c,s in scores.items() if c!=category),default=0)
        if observation['status']!='classified':status='unavailable'
        elif category not in LABELS:status='unsupported-category'
        elif other>=.5 and other-target>=.15:status='category-conflict'
        elif target>=.5 and target-other>=.15:status='category-supported'
        else:status='uncertain'
        rows[key]={'photoID':key[1],'status':status,'categoryScore':target,'competingCategoryScore':other}
    require(set(rows)==set(expected))
    result=[]
    for obj in report['objects']:
        views=[rows[(obj['sourceObjectID'],v['photoID'])] for v in obj['referenceProposal']['selected']]
        supported=sum(v['status']=='category-supported' for v in views)
        conflict=any(v['status']=='category-conflict' for v in views)
        status='conflicting-evidence' if conflict else 'category-corroborated' if supported>=2 else 'insufficient-category-evidence'
        result.append({'sourceObjectID':obj['sourceObjectID'],'category':objects[obj['sourceObjectID']]['category'],
                       'status':status,'views':views,'instanceIdentityVerified':False,'visibilityVerified':False})
    return {'version':VERSION,'reportDigest':digest,'objects':result,'thresholdsCalibrated':False,
            'assetSelectionAllowed':False,'limitations':['classification-is-not-segmentation',
            'background-may-drive-labels','category-agreement-does-not-prove-same-instance']}
