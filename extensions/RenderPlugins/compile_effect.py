"""Compile the private shader entries. The sources have no dependency on a CS tree."""
from pathlib import Path
import argparse, hashlib, json, re, subprocess

def main():
    p=argparse.ArgumentParser()
    p.add_argument('--fxc',type=Path,required=True)
    p.add_argument('--out',type=Path,required=True)
    args=p.parse_args()
    root=Path(__file__).resolve().parent/'effect/Shaders'
    out=args.out.resolve()
    if out.is_relative_to(root) or root.is_relative_to(out):
        raise ValueError('use a separate build folder')
    out.mkdir(exist_ok=True,parents=True)
    entries=[
        ('frame','Frame.cs.hlsl','main','cs',[]),
        ('volume','WaveVolume.cs.hlsl','main','cs',[]),
        ('full','Surface.hlsl','FullVS','vs',[]),
        ('surface','Surface.hlsl','SurfacePS','ps',['PSHADER']),
        ('post','quantum_shatter_post.ps.hlsl','main','ps',[]),
        ('anchor','edge_particles.hlsl','AnchorMain','ps',['EP_ANCHOR_PASS'])]
    for kind in ('Particle','Glass'):
        for stage in ('vs','ps'):
            name=kind.lower()+'_'+stage
            entries.append((name,'edge_particles.hlsl',kind+stage.upper(),stage,['QS_'+name.upper()]))
    report={}
    for name,source,entry,stage,flags in entries:
        exe=out/(name+'.cso')
        asm=out/(name+'.asm')
        flags=['QS_DYNAMIC']+flags
        cmd=[args.fxc,'/nologo','/Ges','/WX','/O3','/T',stage+'_5_0','/E',entry,'/I',root]
        for key in flags:cmd.extend(['/D',key+'=1'])
        subprocess.run(cmd+['/Fo',exe,'/Fc',asm,root/source],cwd=out,check=True,
                       creationflags=subprocess.CREATE_NO_WINDOW,timeout=120)
        count=int(re.findall(r'(\d+) instruction slots',asm.read_text('utf8',errors='replace'))[-1])
        report[name]=dict(source=source,flags=flags,entry=entry,stage=stage,instructions=count,
                          sha256=hashlib.sha256(exe.read_bytes()).hexdigest())
    (out/'entries.json').write_text(json.dumps(report,indent=2),encoding='utf8')
    print('Compiled',len(report),'shader entries')
if __name__=='__main__': main()
