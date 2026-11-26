"""Observed colour-region proposals from source-bound local masks.

The caller must validate raw camera/depth provenance and select foreground
candidates before calling this pure image function. A colour cluster is not a
semantic material, a foreground mask is not identity proof, and nothing here
changes geometry, chooses a 3D asset or authorizes adopting an appearance.
"""
import io
import math
import statistics
from collections import Counter
from PIL import Image, ImageDraw, ImageFilter
from contract import require, sha

VERSION='measured-foreground-colour-regions-v1'


def png(image):
    out=io.BytesIO();image.save(out,format='PNG');return out.getvalue()


def extract(image_data,mask_data,supported_pixels,exclusions,*,source_digest,mask_source_digest):
    """Return diagnostic regions and artifacts. Coordinates are crop pixels.

    supported_pixels come from caller-validated SAME-frame depth. Exclusions are
    normalized auxiliary detection boxes used conservatively for colour only.
    This API deliberately has no fields for world transforms or model edits.
    """
    require(isinstance(image_data,bytes) and len(image_data)<=6_000_000 and sha(image_data)==source_digest)
    require(mask_source_digest==source_digest,'前景蒙版不属于这张来源图。')
    require(isinstance(mask_data,bytes) and len(mask_data)<=8_000_000)
    with Image.open(io.BytesIO(image_data)) as raw:
        require(1<=raw.width<=2048 and 1<=raw.height<=2048);image=raw.convert('RGB')
    with Image.open(io.BytesIO(mask_data)) as raw:
        require(raw.format=='PNG' and raw.mode=='L' and raw.size==image.size,'蒙版坐标与来源图不一致。')
        foreground=raw.copy()
    w,h=image.size
    require(isinstance(supported_pixels,list) and len(supported_pixels)<=20000)
    points=[]
    for point in supported_pixels:
        require(isinstance(point,(list,tuple)) and len(point)==2 and all(type(v) is int for v in point))
        x,y=point;require(0<=x<w and 0<=y<h);points.append((x,y))
    points=list(dict.fromkeys(points))
    require(isinstance(exclusions,list) and len(exclusions)<=64)
    # Erosion applies only to colour sampling; the full foreground is retained.
    sampling=foreground.point(lambda v:255 if v>=200 else 0).filter(ImageFilter.MinFilter(3))
    before=[p for p in points if sampling.getpixel(p)]
    draw=ImageDraw.Draw(sampling);excluded=[]
    for region in exclusions:
        require(isinstance(region,dict) and isinstance(region.get('label'),str))
        score=region.get('score');box=region.get('boxUV')
        require(type(score) in (float,int) and math.isfinite(score) and 0<=score<=1)
        require(isinstance(box,list) and len(box)==4 and all(type(v) in (float,int) and math.isfinite(v) and 0<=v<=1 for v in box))
        require(box[0]<box[2] and box[1]<box[3])
        if score<.25:continue
        rect=[int(box[0]*w),int(box[1]*h),min(w-1,math.ceil(box[2]*w)-1),min(h-1,math.ceil(box[3]*h)-1)]
        draw.rectangle(rect,fill=0);excluded.append(region)
    retained=[p for p in before if sampling.getpixel(p)]
    removed=1-len(retained)/len(before) if before else 0
    report={'version':VERSION,'sourceDigest':source_digest,'maskDigest':sha(mask_data),
        'supportedInputPixels':len(points),'foregroundSupportedPixels':len(before),
        'retainedSupportedPixels':len(retained),'excludedSupportedFraction':removed,'exclusions':excluded,
        'depthProvenanceValidatedHere':False,'depthProvenanceRequirement':'validated by caller before invocation',
        'semanticIdentityVerified':False,'materialTypeVerified':False,'fullSurfaceCoverageVerified':False,
        'assetSelectionAllowed':False,'geometryChanged':False,'finalAppearanceAccepted':False,
        'status':'insufficient-supported-pixels','primaryColour':None,'regions':[]}
    artifacts={'foreground-mask.png':png(foreground),'colour-mask.png':png(sampling)}
    if len(before)>=40 and removed>.6:
        report['status']='auxiliary-exclusion-ambiguous';return report,artifacts
    if len(retained)<40 or len(before)/max(1,len(points))<.2:return report,artifacts
    # Fit observed colours only; do not let a transparent black background become
    # the dominant region. Pillow/cloth removal affects sampling, never geometry.
    swatch=Image.new('RGB',(len(retained),1));swatch.putdata([image.getpixel(p) for p in retained])
    fitted=swatch.quantize(colors=4,method=Image.Quantize.MEDIANCUT,dither=Image.Dither.NONE)
    assignments=list(fitted.getdata());colours=fitted.getpalette();regions=[]
    for ident,count in sorted(Counter(assignments).items(),key=lambda p:(-p[1],p[0])):
        pixels=[image.getpixel(p) for p,label in zip(retained,assignments) if label==ident]
        rgb=[round(statistics.median(c[i] for c in pixels)) for i in range(3)]
        regions.append({'id':ident+1,'sampleCount':count,'sampleFraction':count/len(retained),
            'observedColour':'#'+''.join(f'{v:02X}' for v in rgb),'semanticMaterial':None})
    reference=image.convert('RGBA');reference.putalpha(foreground)
    reference=Image.alpha_composite(Image.new('RGBA',image.size,(0,0,0,0)),reference)
    quantized=image.quantize(palette=fitted,dither=Image.Dither.NONE).convert('RGBA');quantized.putalpha(sampling)
    quantized=Image.alpha_composite(Image.new('RGBA',image.size,(0,0,0,0)),quantized)
    artifacts.update({'foreground-reference.png':png(reference),'observed-colour-regions.png':png(quantized)})
    report.update(status='colour-region-proposal',primaryColour=regions[0]['observedColour'],regions=regions,
        meaning='Observed sRGB regions only; illumination, soft accessories and mask errors may remain.')
    report['artifactDigests']={name:sha(data) for name,data in artifacts.items()}
    return report,artifacts
