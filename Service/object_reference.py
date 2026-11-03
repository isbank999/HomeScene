"""Local object reference candidates. No API request and no source-image edits.

The full context crop remains the default for thin-part furniture; a foreground
mask is never proof that metal legs, casters or the back have been retained.
"""
import io,json,math,os,subprocess,tempfile,uuid
from pathlib import Path
from PIL import Image,ImageStat
from contract import Failure,canonical,require,sha
from photo_materials import display_image
from engine import atomic
VERSION='object-reference-candidates-v1'
THIN_PARTS={'chair','table','lamp'}


def context_bounds(box,size,category):
    w,h=size;l,t,r,b=box;bw,bh=r-l,b-t
    require(w>0 and h>0 and 0<=l<r<=w and 0<=t<b<=h)
    # Context is actual observed pixels, not a fabricated extension of a chair.
    margin_x=max(16,round(bw*.14));top=max(12,round(bh*.06));bottom=max(20,round(bh*(.65 if category in THIN_PARTS else .14)))
    return [max(0,l-margin_x),max(0,t-top),min(w,r+margin_x),min(h,b+bottom)]


def candidates(photo,data,full_mask,metadata,category):
    image=display_image(photo,data);require(metadata.get('prepared') is True and metadata.get('sourceDigest')==sha(data))
    with Image.open(io.BytesIO(full_mask)) as mask:
        require(mask.format=='PNG' and mask.mode=='RGBA' and mask.size==image.size,'参考蒙版与原图坐标不一致。')
        alpha=mask.getchannel('A');box=alpha.point(lambda x:255 if x>=16 else 0).getbbox();require(box is not None)
        bounds=context_bounds(box,image.size,category);crop=image.crop(bounds)
        if min(crop.size)<256:bounds=[0,0,*image.size];crop=image.copy()
        # Use original, correctly oriented photo pixels, not colors from a mask
        # renderer or an invented stock-material palette.
        crop.thumbnail((2048,2048),Image.Resampling.LANCZOS);out=io.BytesIO();crop.save(out,format='JPEG',quality=95)
        context=out.getvalue();cutout=mask.crop(box);out=io.BytesIO();cutout.save(out,format='PNG');isolated=out.getvalue()
    classifications=metadata.get('classifications',[])
    require(isinstance(classifications,list) and len(classifications)<=24 and all(isinstance(c,dict) and isinstance(c.get('identifier'),str) and type(c.get('confidence')) in (float,int) and math.isfinite(c['confidence']) and 0<=c['confidence']<=1 for c in classifications))
    l,t,r,b=box;w,h=image.size;fraction=(r-l)*(b-t)/(w*h)
    score=metadata.get('categoryScore',0);require(type(score) in (float,int) and math.isfinite(score) and 0<=score<=1)
    # Soft ranking only: no score/photocount can force a user to retake photos.
    framing=max(.1,1-abs(fraction-.5));quality=score*framing
    receipt={'version':VERSION,'sourcePhotoID':photo['id'],'roomID':photo['roomID'],'sourceDigest':photo['digest'],
        'sourceDisplaySize':[w,h],'foregroundBoundsPixels':list(box),'contextBoundsPixels':bounds,'outputContextSize':list(crop.size),
        'contextDigest':sha(context),'isolatedDigest':sha(isolated),'preferredReference':'context.jpg',
        'category':category,'categoryScore':score,'rankingScore':quality,'classifications':classifications,
        'targetSelection':metadata.get('targetSelection','unknown'),'objectIdentityVerified':False,
        'thinPartsMayBeMissing':True,'contextIsObservedPixels':True,'newPhotosRequired':False,'generationCalls':0,'visualAcceptance':False}
    return context,isolated,receipt


class LocalReferencePreparer:
    def __init__(self,root,executable,timeout=30):
        self.root=Path(root).resolve();self.root.mkdir(parents=True,exist_ok=True,mode=0o700)
        self.executable=Path(executable).resolve();require(self.executable.is_file() and not self.executable.is_symlink())
        self.helper_digest=sha(self.executable.read_bytes());self.timeout=max(5,min(60,timeout))
        self.algorithm_digest=sha(Path(__file__).read_bytes())
    def prepare(self,photo,data,category):
        # Normalize once before native processing so custom AR displayRotation
        # and native EXIF orientation cannot silently disagree.
        image=display_image(photo,data);out=io.BytesIO();image.save(out,format='JPEG',quality=97);upright=out.getvalue()
        normalized={**photo,'digest':sha(upright),'width':image.width,'height':image.height,'pose':None}
        key=sha(canonical({'version':VERSION,'sourceDigest':photo['digest'],'photoID':photo['id'],'roomID':photo['roomID'],
                           'category':category,'helperDigest':self.helper_digest,'algorithmDigest':self.algorithm_digest,'uprightDigest':sha(upright)}))
        final=self.root/key
        repaired=False
        if final.is_dir():
            try:
                receipt=json.loads((final/'reference.json').read_bytes())
                require(receipt['sourceDigest']==photo['digest'] and receipt['sourcePhotoID']==photo['id'] and receipt['roomID']==photo['roomID'])
                require(sha((final/'context.jpg').read_bytes())==receipt['contextDigest'] and sha((final/'isolated.png').read_bytes())==receipt['isolatedDigest'])
                return final,receipt
            except (OSError,ValueError,KeyError,TypeError,Failure):
                # Generated cache only: quarantine the broken copy, leave all
                # original photos/home files intact, and regenerate locally.
                try:final.rename(self.root/('.damaged-'+uuid.uuid4().hex));repaired=True
                except FileNotFoundError:pass
        with tempfile.TemporaryDirectory(prefix='.reference-',dir=self.root) as temp:
            stage=Path(temp);atomic(stage/'upright.jpg',upright)
            fallback=image.copy();fallback.thumbnail((2048,2048),Image.Resampling.LANCZOS);buffer=io.BytesIO();fallback.save(buffer,format='JPEG',quality=95);fallback_data=buffer.getvalue()
            env={'PATH':'/usr/bin:/bin','LANG':'en_US.UTF-8','TMPDIR':str(stage)}
            try:
                with (stage/'native.log').open('wb') as log:
                    result=subprocess.run([str(self.executable),str(stage/'upright.jpg'),str(stage/'native'),category],
                        stdout=log,stderr=subprocess.STDOUT,env=env,timeout=self.timeout)
                require(result.returncode==0,'本机未完成主体分离；可以继续使用原照片。')
                meta=json.loads((stage/'native/preparation.json').read_bytes())
                context,isolated,receipt=candidates(normalized,upright,(stage/'native/object-full.png').read_bytes(),meta,category)
                receipt.update(sourcePhotoID=photo['id'],roomID=photo['roomID'],sourceDigest=photo['digest'],uprightDigest=sha(upright),
                               nativeHelperDigest=self.helper_digest,nativeSeconds=meta['seconds'])
            except (OSError,ValueError,KeyError,TypeError,subprocess.TimeoutExpired,Failure):
                # No fabricated mask and no retake gate. This fallback is also
                # cacheable, and retains the same existing photo identity.
                context=fallback_data;isolated=b'';receipt={'version':VERSION,'sourcePhotoID':photo['id'],'roomID':photo['roomID'],'sourceDigest':photo['digest'],
                    'contextDigest':sha(context),'isolatedDigest':sha(isolated),'preferredReference':'context.jpg','category':category,
                    'rankingScore':0,'fallback':'original-upright-photo','newPhotosRequired':False,'generationCalls':0,'visualAcceptance':False}
            publish=stage/'result';publish.mkdir();atomic(publish/'context.jpg',context);atomic(publish/'isolated.png',isolated);atomic(publish/'reference.json',canonical(receipt))
            if repaired:receipt['cacheRepaired']=True;atomic(publish/'reference.json',canonical(receipt))
            # Concurrent identical work can reuse the already verified winner.
            try:publish.rename(final)
            except FileExistsError:return self.prepare(photo,data,category)
        return final,receipt


def collect(source,room_id,object_id,load,preparer,*,workers=2):
    """Rank existing room photos for one source object, without paid analysis.

    Category similarity is evidence for reference selection, not proof of an
    exact object ID when a room contains several similar chairs/tables.
    """
    from concurrent.futures import ThreadPoolExecutor,as_completed
    room=next((r for r in source['layout']['rooms'] if r['id']==room_id),None);require(room is not None)
    item=next((o for o in room['sourceObjects'] if o['id']==object_id and o['kind']=='furniture'),None);require(item is not None)
    photos=[p for p in source['photos'] if p['roomID']==room_id];require(photos,'当前房间没有已留存参考。')
    require(1<=len(photos)<=300 and type(workers) is int and 1<=workers<=2)
    def prepare(photo):
        directory,receipt=preparer.prepare(photo,load(photo),item['category'])
        return {'directory':str(directory),'receipt':receipt}
    results=[]
    with ThreadPoolExecutor(max_workers=workers) as pool:
        for future in as_completed([pool.submit(prepare,p) for p in photos]):results.append(future.result())
    results.sort(key=lambda value:(-value['receipt'].get('rankingScore',0),value['receipt']['sourcePhotoID']))
    return {'version':VERSION,'inputDigest':source['inputDigest'],'roomID':room_id,'sourceID':object_id,'category':item['category'],
            'similarScannedObjectCount':sum(o['kind']=='furniture' and o['category']==item['category'] for o in room['sourceObjects']),
            'references':results,'preferredPhotoID':results[0]['receipt']['sourcePhotoID'],'objectIdentityVerified':False,
            'newPhotosRequired':False,'generationCalls':0,'canAutoSubmitGeneration':False}
