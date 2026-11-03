#include <metal_stdlib>
#include <RealityKit/RealityKit.h>
using namespace metal;

// Pose and depth belong to the same sensor frame. Projection uses native sensor
// coordinates, independent of portrait/landscape display orientation.
float homeSceneGuideFloat(texture2d<half> data,uint index)
{
    uint3 low=uint3(round(float3(data.read(uint2(index*2,0)).rgb)*255.0f));
    uint high=uint(round(float(data.read(uint2(index*2+1,0)).r)*255.0f));
    return as_type<float>(low.x | (low.y<<8) | (low.z<<16) | (high<<24));
}
float3 homeSceneGuideProjection(float3 world,texture2d<half> data)
{
    float4x4 pose;
    for (uint c=0;c<4;c++) { for (uint r=0;r<4;r++) { pose[c][r]=homeSceneGuideFloat(data,c*4+r); } }
    float3 p=(pose*float4(world,1)).xyz;
    float z=-p.z;
    return float3(homeSceneGuideFloat(data,16)*p.x+homeSceneGuideFloat(data,18)*z,
                  -homeSceneGuideFloat(data,17)*p.y+homeSceneGuideFloat(data,19)*z,z);
}
bool homeSceneGuideVisible(float3 projected,texture2d<half> data)
{
    if (projected.z<0.18f || projected.z>6.0f) { return false; }
    float2 uv=projected.xy/projected.z;
    if (any(uv<0.0f) || any(uv>=1.0f)) { return false; }
    uint2 pixel=uint2(uv*float2(data.get_width(),data.get_height()-1));pixel.y+=1;
    uint3 packed=uint3(round(float3(data.read(pixel).rgb)*255.0f));
    float depth=float(packed.x | (packed.y<<8))*0.001f;
    return packed.z>0 && depth>0 && abs(depth-projected.z)<=max(0.10f,projected.z*0.04f);
}

// Guidance only: preserve the camera between sparse world-space grid lines.
// It never becomes a material on the exported room.
[[visible]]
void homeSceneScanGridGeometry(realitykit::geometry_parameters params)
{
    float3 p=params.geometry().model_position();
    float3 world=(params.uniforms().model_to_world()*float4(p,1)).xyz;
    float3 n=abs(params.uniforms().normal_to_world()*params.geometry().normal());
    float axis=n.x>n.y && n.x>n.z ? 0.0f:(n.y>n.z ? 1.0f:2.0f);
    params.geometry().set_custom_attribute(float4(world,axis));
    if (params.uniforms().custom_parameter().z>0.5f) {
        float3 projected=homeSceneGuideProjection(world,params.textures().custom());
        params.geometry().set_uv0(projected.xy);params.geometry().set_uv1(float2(projected.z,0));
    }
    float4x4 transform=params.uniforms().model_to_view();
    float3 view=(transform*float4(p,1)).xyz;
    float magnitude=length(view);
    if (magnitude>0.01f) {
        float3x3 rotation=float3x3(transform[0].xyz,transform[1].xyz,transform[2].xyz);
        params.geometry().set_model_position_offset(transpose(rotation)*(-view/magnitude)*0.002f);
    }
}
[[visible]]
void homeSceneScanGrid(realitykit::surface_parameters params)
{
    float4 attribute=params.geometry().custom_attribute();
    float3 position=attribute.xyz/max(params.uniforms().custom_parameter().x,0.01f);
    float3 footprint=max(fwidth(position),float3(0.00001f));
    float3 distance=abs(fract(position+0.5f)-0.5f)/footprint;
    float2 selected=attribute.w<0.5f ? distance.yz:(attribute.w<1.5f ? distance.xz:distance.xy);
    float2 rate=attribute.w<0.5f ? footprint.yz:(attribute.w<1.5f ? footprint.xz:footprint.xy);
    // Subpixel or grazing grids fade instead of merging into a coloured veil.
    float2 visibility=1.0f-smoothstep(float2(0.10f),float2(0.25f),rate);
    float2 lines=(1.0f-smoothstep(float2(0.25f),float2(0.8f),selected))*visibility;
    half alpha=half(max(lines.x,lines.y)*params.uniforms().custom_parameter().y);
    if (alpha<0.025h) { discard_fragment(); }
    if (params.uniforms().custom_parameter().z>0.5f &&
        !homeSceneGuideVisible(float3(params.geometry().uv0(),params.geometry().uv1().x),params.textures().custom())) { discard_fragment(); }
    params.surface().set_emissive_color(half3(params.material_constants().base_color_tint()));
    params.surface().set_opacity(alpha);
}

[[visible]]
void homeSceneScanEdgeGeometry(realitykit::geometry_parameters params)
{
    float4x4 transform=params.uniforms().model_to_view();
    float3x3 rotation=float3x3(transform[0].xyz,transform[1].xyz,transform[2].xyz);
    float side=params.geometry().uv0().x;
    float3 direction=params.geometry().normal();
    float3 axis=abs(direction.y)<0.9f ? float3(0,1,0):float3(1,0,0);
    float3 originalSide=normalize(cross(direction,axis))*0.0001f;
    float3 center=params.geometry().model_position()-originalSide*side;
    if (params.uniforms().custom_parameter().z>0.5f) {
        float3 world=(params.uniforms().model_to_world()*float4(center,1)).xyz;
        params.geometry().set_custom_attribute(float4(homeSceneGuideProjection(world,params.textures().custom()),0));
    }
    float3 view=(transform*float4(center,1)).xyz;
    float3 across=cross(normalize(view),rotation*direction);
    float magnitude=length(across);
    if (magnitude<0.0001f) { return; }
    float width=max(abs(view.z),0.01f)*params.uniforms().custom_parameter().x/max(abs(params.uniforms().view_to_projection()[1][1]),0.1f);
    float3 offset=transpose(rotation)*(across/magnitude*side*width-normalize(view)*0.006f)-originalSide*side;
    params.geometry().set_model_position_offset(offset);
}
[[visible]]
void homeSceneScanEdge(realitykit::surface_parameters params)
{
    float edge=abs(params.geometry().uv0().x);
    float aa=max(fwidth(edge),0.001f);
    half alpha=half(1.0f-smoothstep(1.0f-aa,1.0f,edge));
    if (alpha<0.025h) { discard_fragment(); }
    if (params.uniforms().custom_parameter().z>0.5f &&
        !homeSceneGuideVisible(params.geometry().custom_attribute().xyz,params.textures().custom())) { discard_fragment(); }
    half border=half(smoothstep(0.45f,0.65f,edge));
    params.surface().set_emissive_color(mix(half3(0.3h,0.96h,1.0h),half3(0.008h,0.035h,0.045h),border));
    params.surface().set_opacity(alpha);
}

// Pass an inverse-transpose world normal explicitly. This remains correct under
// the existing nonuniform furniture stretches and parent room rotations.
[[visible]]
void homeSceneToonGeometry(realitykit::geometry_parameters params)
{
    float3 normal=params.uniforms().normal_to_world()*params.geometry().normal();
    float magnitude=length(normal);
    params.geometry().set_custom_attribute(float4(magnitude>1e-8f ? normal/magnitude:float3(0,1,0),0));
    // RealityKit's standard material UV scale/rotation/offset is not automatic in custom shaders.
    params.geometry().set_uv0(params.uniforms().uv0_transform()*params.geometry().uv0()+params.uniforms().uv0_offset());
}

[[visible]]
void homeSceneToonSurface(realitykit::surface_parameters params)
{
    half3 color=half3(params.material_constants().base_color_tint());
    if (params.uniforms().custom_parameter().x>0.5f) {
        constexpr sampler texSampler(coord::normalized,address::repeat,filter::linear,mip_filter::linear);
        float2 uv=params.geometry().uv0();
        // USD/RealityKit standard base-color textures use this vertical orientation.
        uv.y=1.0f-uv.y;
        color*=params.textures().base_color().sample(texSampler,uv).rgb;
    }
    float3 normal=params.geometry().custom_attribute().xyz;
    float magnitude=length(normal);
    normal=magnitude>1e-8f ? normal/magnitude:float3(0,1,0);
    float incidence=dot(normal,normalize(float3(-0.45f,0.80f,0.40f)));
    if (params.uniforms().custom_parameter().y>0.5f) {
        // A broad warm key and cooler fill soften the miniature without bleaching
        // the observed finish or turning its unlit sides black. Stable in world space.
        half exposure=half(smoothstep(-0.35f,0.90f,incidence));
        half3 studio=mix(half3(0.66h,0.69h,0.73h),half3(1.02h,1.0h,0.96h),exposure);
        // Cream paint should remain cream on the shaded side of a dollhouse.
        // Lift only pale, near-neutral finishes; keep photographed wood and
        // upholstery contrast intact. This is day presentation, not relighting evidence.
        half luminance=dot(color,half3(0.2126h,0.7152h,0.0722h));
        half chroma=max(color.r,max(color.g,color.b))-min(color.r,min(color.g,color.b));
        half pale=smoothstep(0.58h,0.82h,luminance)*(1.0h-smoothstep(0.15h,0.32h,chroma));
        half3 creamStudio=mix(half3(0.87h,0.855h,0.83h),half3(1.02h,1.0h,0.96h),exposure);
        params.surface().set_emissive_color(color*mix(studio,creamStudio,pale));
    } else {
        // Neutral/night keep the existing three bands for comparison and legacy display.
        float diffuse=max(0.0f,incidence);
        half band=diffuse<0.25f ? half(0.45f):(diffuse<0.65f ? half(0.72f):half(1.0f));
        params.surface().set_emissive_color(color*band);
    }
    params.surface().set_opacity(1.0h);
}

[[visible]]
void homeSceneOutlineGeometry(realitykit::geometry_parameters params)
{
    float3 normal=params.uniforms().normal_to_world()*params.geometry().normal();
    float magnitude=length(normal);
    if (magnitude<1e-8f) { return; }
    normal/=magnitude;
    float4 view=params.uniforms().model_to_view()*float4(params.geometry().model_position(),1);
    float projectionScale=max(abs(params.uniforms().view_to_projection()[1][1]),0.1f);
    float width=clamp(abs(view.z)*params.uniforms().custom_parameter().x/projectionScale,0.0002f,0.02f);
    float3 offset=(params.uniforms().world_to_model()*float4(normal*width,0)).xyz;
    params.geometry().set_model_position_offset(offset);
}

[[visible]]
void homeSceneOutlineSurface(realitykit::surface_parameters params)
{
    params.surface().set_emissive_color(half3(0.012h,0.015h,0.022h));
    params.surface().set_opacity(1.0h);
}
