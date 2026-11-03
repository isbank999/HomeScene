"""Offline local-revision study. No provider calls or automatic edit-region inference.

The accepted baseline remains the canvas. An explicit internal mask limits which
pixels a future candidate may change; this is not proof of correct room geometry.
"""
import base64
import io
from PIL import Image, ImageOps
from contract import require,sha,canonical

VERSION='miniature-local-revision-study-v1'


def read_png(data,mode):
    require(isinstance(data,bytes) and 0<len(data)<=30_000_000)
    with Image.open(io.BytesIO(data)) as image:
        require(image.format=='PNG' and 256<=min(image.size) and max(image.size)<=2048,
            '局部调整需要原尺寸PNG，原图保留。')
        return image.convert(mode)


def prepare(baseline,editable_mask):
    image=read_png(baseline,'RGB');mask=read_png(editable_mask,'L')
    require(image.size==mask.size,'调整范围与原图不一致。')
    bounds=mask.getbbox();require(bounds is not None,'尚未指定局部调整范围。')
    width,height=image.size
    require(bounds[0]>0 and bounds[1]>0 and bounds[2]<width and bounds[3]<height,
        '局部调整不能改变整个画布边界。')
    edited=sum(value>0 for value in mask.tobytes())
    require(edited/(width*height)<=.55,'调整范围过大，请保留原有结构。')
    return {'version':VERSION,'baselineDigest':sha(baseline),'editableMaskDigest':sha(editable_mask),
        'size':list(image.size),'editablePixels':edited,'protectedPixels':width*height-edited,
        'externalCalls':0,'requiresHumanReview':True,'spatialQualityVerified':False,
        'full2DApproval':False,'threeDGenerated':False}


def compose(baseline,editable_mask,candidate,receipt):
    require(receipt==prepare(baseline,editable_mask),'调整依据已变化，原图保留。')
    image=read_png(baseline,'RGB');mask=read_png(editable_mask,'L');proposed=read_png(candidate,'RGBA')
    require(image.size==proposed.size,'候选尺寸发生变化，不能拉伸或裁切原户型。')
    # Transparent candidate regions keep the original instead of erasing it.
    over=image.convert('RGBA');over.alpha_composite(proposed)
    result=Image.composite(over.convert('RGB'),image,mask)
    output=io.BytesIO();result.save(output,format='PNG');data=output.getvalue()
    return data,{**receipt,'candidateDigest':sha(candidate),'resultDigest':sha(data),
        'protectedPixelsUnchanged':True,'formal2DApproval':False,'homeAdopted':False}


def edit_payload(baseline,editable_mask,guide,instruction,*,model,references=()):
    """Prepare only; never submits or grants permission to spend.

    Our mask uses white for editable. The provider mask instead uses transparent
    pixels for editable, and applies to the FIRST image (the original canvas).
    A guide is a source-space cue, not a calibrated image-space correspondence.
    """
    receipt=prepare(baseline,editable_mask)
    read_png(guide,'RGB')
    require(isinstance(instruction,str) and 0<len(instruction.strip())<=24000)
    require(isinstance(model,str) and 0<len(model)<=200)
    require(isinstance(references,(list,tuple)) and len(references)<=12)
    mask=read_png(editable_mask,'L')
    # Fractional compositing weights still mean editable in the API mask.
    alpha=ImageOps.invert(mask.point(lambda value:255 if value else 0))
    provider_mask=Image.new('RGBA',mask.size,(255,255,255,255));provider_mask.putalpha(alpha)
    buffer=io.BytesIO();provider_mask.save(buffer,format='PNG');mask_bytes=buffer.getvalue()
    def url(data,mime):
        encoded='data:'+mime+';base64,'+base64.b64encode(data).decode()
        require(len(encoded)<=20_971_520,'参考图片超过单图传输上限。')
        return {'image_url':encoded}
    images=[url(baseline,'image/png'),url(guide,'image/png')]
    for raw in references:
        require(isinstance(raw,bytes) and 0<len(raw)<=12_000_000)
        with Image.open(io.BytesIO(raw)) as reference:
            require(reference.format in ('PNG','JPEG') and max(reference.size)<=4096)
            mime='image/png' if reference.format=='PNG' else 'image/jpeg'
        images.append(url(raw,mime))
    prompt=('Edit image 1 locally; it is the original miniature home canvas, not a style reference. '
        'Keep its camera, room outlines, room relationships, materials and all unaffected content. '
        'The transparent mask marks the only editable region. Image 2 supplies source-layout cues; '
        'it is not the desired new composition. Later images are appearance references only. '
        'Do not redraw, orbit, crop, resize or reframe the whole home. '
        'If the requested local change cannot fit, preserve the original rather than move other rooms. '
        'Return one complete canvas with the original pixel dimensions. Requested change: '+instruction)
    payload={'model':model,'images':images,'mask':url(mask_bytes,'image/png'),
        'n':1,'size':'auto','quality':'medium','background':'opaque','output_format':'png','prompt':prompt}
    return payload,{**receipt,'requestDigest':sha(canonical(payload)),'providerMaskDigest':sha(mask_bytes),
        'guideDigest':sha(guide),'referenceDigests':[sha(r) for r in references],
        'imageCount':len(images),'maximumProviderCalls':1,'automaticallyRetry':False,
        'providerMaskCompatibilityVerified':False,'grantsGenerationAuthorization':False}


def finalize_edit(baseline,editable_mask,candidate):
    """The API mask is advisory; enforce outside-mask preservation locally.

    Deliberately reject changed dimensions instead of resizing the generated
    result onto the source and silently changing its camera correspondence.
    """
    png,report=compose(baseline,editable_mask,candidate,prepare(baseline,editable_mask))
    return png,{**report,'requiresHumanReview':True,
        'providerMaskCompatibilityVerified':False,'seamsVerified':False}
