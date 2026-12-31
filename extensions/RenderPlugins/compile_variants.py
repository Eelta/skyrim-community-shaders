"""Build paired vertex shaders from a read-only merged Community Shaders tree.

Only the local add-on receives these shader objects. No core source file or
global compiler setting is changed. The unmodified executable and signatures
serve as exact-match keys for the currently bound vertex programs.
"""
from pathlib import Path
import argparse, itertools, subprocess, json, struct, concurrent.futures
from hashlib import sha256
src=Path(__file__).resolve().parent/'effect/Shaders'

def extend(family, text):
    def once(key, replacement):
        nonlocal text
        if text.count(key)!=1:raise ValueError(f"Unknown {family} vertex interface: {key}")
        text=text.replace(key,replacement)
    if family=='Lighting':
        key='row_major float4x4 ViewProj : packoffset(c8);'
        once(key,key+'''
    float4 QsEye : packoffset(c40);
    float4 QsPreviousEye : packoffset(c41);''')
        key='vsout.Position = viewPos;'
        once(key,'''{
        float3 offset = QuantumShatter::WpoDisplacement(worldPosition.xyz + QsEye.xyz, length(worldPosition.xyz));
        previousWorldPosition.xyz += QuantumShatter::PreviousDisplacement(
            previousWorldPosition.xyz + QsPreviousEye.xyz, length(previousWorldPosition.xyz), offset);
        [branch] if (any(offset != 0)) {
            worldPosition.xyz += offset;
            viewPos = mul(ViewProj, worldPosition);
        }
    }
    '''+key)
    else:
        key='positionCS = mul(modelViewProj, positionMS);'
        once(key,key+'''
    {
        precise float4 ws = float4(mul(World, positionMS).xyz,1);
        float3 offset = QuantumShatter::WpoDisplacement(ws.xyz + FrameBuffer::CameraPosAdjust.xyz, length(ws.xyz));
        [branch] if (any(offset != 0)) {
            ws.xyz += offset;
            positionCS = mul(FrameBuffer::CameraViewProj, ws);
        }
    }''')
    return '#define QUANTUM_SHATTER_MATERIAL 1\n#include "WpoMaterial.hlsli"\n'+text

def interface(dx):
    if dx[:4]!=b'DXBC':raise ValueError('expected DXBC')
    n=struct.unpack_from('<I',dx,28)[0]
    p={}
    for i in struct.unpack_from('<%dI'%n,dx,32):
        tag,size=struct.unpack_from('<4sI',dx,i)
        p[tag]=dx[i:i+size+8]
    return p[b'ISGN']+p[b'OSGN'], p[b'SHEX']

def base_groups(family):
    if family=='Lighting':
        for vc,projected,mspace,land in itertools.product([False,True],repeat=4):
            if land and (not vc or projected or mspace):continue
            for wind in ([False,True] if vc and not land else [False]):
                yield tuple(m for flag,m in [(vc,'VC'),(projected,'PROJECTED_UV'),(mspace,'MODELSPACENORMALS'),
                    (land,'LANDSCAPE'),(wind,'TREE_WIND')] if flag)
    else:
        paths=['','DEBUG_SHADOWSPLIT','RENDER_SHADOWMAP_CLAMPED','RENDER_DEPTH RENDER_SHADOWMAP',
               'RENDER_DEPTH RENDER_SHADOWMAP RENDER_SHADOWMAP_CLAMPED',
               'RENDER_DEPTH RENDER_SHADOWMAP RENDER_SHADOWMAP_PB',
               'RENDER_DEPTH','RENDER_SHADOWMAP','RENDER_SHADOWMAP RENDER_SHADOWMAP_CLAMPED',
               'RENDER_SHADOWMAP RENDER_SHADOWMAP_PB','RENDER_SHADOWMAP RENDER_SHADOWMAP_PB RENDER_SHADOWMAP_CLAMPED',
               'RENDER_NORMAL','RENDER_NORMAL RENDER_NORMAL_CLAMP','RENDER_NORMAL RENDER_NORMAL_FALLOFF',
               'RENDER_BASE_TEXTURE','RENDER_NORMAL_CLEAR','RENDER_SHADOWMASK','RENDER_SHADOWMASKSPOT',
               'RENDER_SHADOWMASKPB','RENDER_SHADOWMASKDPB','ADDITIONAL_ALPHA_MASK','RENDER_DEPTH ADDITIONAL_ALPHA_MASK']
        for route in paths:
            for vc,norm,alpha in itertools.product([False,True],repeat=3):
                for wind in ([False,True] if vc else [False]):
                    flags=['TEXTURE']+[m for f,m in [(vc,'VC'),(norm,'NORMALS'),(alpha,'ALPHA_TEST'),(wind,'TREE_WIND')] if f]
                    yield tuple(flags+route.split())
        for route in ['RENDER_DEPTH','RENDER_SHADOWMAP','RENDER_SHADOWMAP RENDER_SHADOWMAP_CLAMPED','RENDER_NORMAL_CLEAR']:
            yield tuple(route.split())

def groups(family):
    # Color management changes the fog interpolation in the vertex program.
    # Preserve the original working space in every replacement, including ACEScg.
    if family=='Lighting':
        flags=list(base_groups(family))
        for extra in [(),('ENABLE_LL',),('ENABLE_LL','ENABLE_ACESCG')]:
            for path in flags:
                yield path+extra
        return
    # Tree animations, LOD, and screen-space passes keep their native programs.
    yield from base_groups(family)

def main():
    parser=argparse.ArgumentParser()
    for name in ('fxc','shaders','work'):parser.add_argument('--'+name,type=Path,required=True)
    parser.add_argument('--jobs',type=int,default=3)
    args=parser.parse_args()
    root=args.shaders.resolve(strict=True)
    work=args.work.resolve()
    if work.is_relative_to(root) or root.is_relative_to(work):raise ValueError('separate output folder required')
    work.mkdir(parents=True,exist_ok=True)
    plan=[]
    for family in ('Lighting','Utility'):
        original=(root/(family+'.hlsl')).read_text(encoding='utf-8-sig')
        for suffix,code in [('A',original),('B',extend(family,original))]:
            (work/(family+suffix+'.hlsl')).write_text(code,encoding='utf8')
        for flags in groups(family):
            # Unchanged pairs from code paths with no world position are deliberately excluded.
            plan.append((len(plan),family,flags))
    def compile_job(job):
        num,family,flags=job
        result=[]
        for suffix in ['A','B']:
            dest=work/(str(num)+suffix+'.cso')
            cmd=[args.fxc,'/nologo','/T','vs_5_0','/E','main','/O3','/Ges','/Vd','/I',root,'/I',src,'/D','VSHADER=1']
            for flag in flags:cmd+=['/D',flag+'=1']
            p=subprocess.run(cmd+['/Fo',dest,work/(family+suffix+'.hlsl')],cwd=work,
                capture_output=True,creationflags=subprocess.CREATE_NO_WINDOW,timeout=60)
            if p.returncode:raise ValueError((family,suffix,flags,(p.stdout+p.stderr)[:1250]))
            variant=dest.read_bytes()
            sign,program=interface(variant)
            result.append((variant,sign,program))
        base,changed=result
        if base[1]!=changed[1] or base[2]==changed[2]:
            raise ValueError(('signature or displacement',family,flags))
        return (family,flags,base[1]+base[2],changed[0])
    unique={}
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        for family,flags,match,vs in pool.map(compile_job,plan):
            key=(family,match)
            if key in unique and interface(unique[key][0])!=interface(vs):
                raise ValueError(('ambiguous',family,flags))
            unique.setdefault(key,(vs,[]))[1].append(flags)
    report=[]
    with (work/'bindings.qsv').open('wb') as f:
        f.write(struct.pack('<4sI',b'QSV1',len(unique)))
        for (family,match),(shader,flags) in unique.items():
            f.write(struct.pack('<III',1 if family=='Lighting' else 2,len(match),len(shader)))
            f.write(match);f.write(shader)
            report.append(dict(family=family,variants=flags,match=sha256(match).hexdigest(),shader=sha256(shader).hexdigest()))
    (work/'bindings.json').write_text(json.dumps(report,indent=2),encoding='utf8')
    print(len(plan),'compiled and verified pairs,',len(unique),'different programs')
if __name__=='__main__':main()
