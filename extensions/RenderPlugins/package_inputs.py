"""Assemble local-only resource inputs. Never commit the output directory."""
import argparse
from pathlib import Path
import zlib

def main():
    p=argparse.ArgumentParser()
    for arg in ('images','shaders','variants','out'):
        p.add_argument('--'+arg,type=Path,required=True)
    a=p.parse_args()
    files={x:a.images/x for x in ('qs_wave.rgba','qs_source.bc','qs_optics.rgba','qs_facets.rgba')}
    for entry in ('surface','frame','full','post','anchor','volume','glass_ps','glass_vs','particle_ps','particle_vs'):
        files[entry+'.cso']=a.shaders/(entry+'.cso')
    files['bindings.qsv']=a.variants/'bindings.qsv'
    out=a.out.resolve()
    if any(out==x.parent.resolve() for x in files.values()):
        raise ValueError('keep build output separate')
    out.mkdir(exist_ok=True,parents=True)
    index=[]
    for name,source in files.items():
        data=source.read_bytes()
        (out/name).write_bytes(data)
        index.append(f'{name} {len(data)} {zlib.crc32(data)}\n')
    (out/'checksums.txt').write_text(''.join(index),encoding='ascii')
if __name__=='__main__': main()
