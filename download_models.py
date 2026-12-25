"""Explicit installation step. Downloads public weights only; never reads projects."""
import json
import os
import shutil
from pathlib import Path
os.environ['HF_HUB_DISABLE_TELEMETRY']='1'
os.environ['HF_HUB_DISABLE_XET']='1'
from huggingface_hub import snapshot_download, HfApi

ROOT=Path(__file__).resolve().parent
PACKAGES={
 'flux-4b':('AbstractFramework/flux.2-klein-4b-4bit','4540c0084d0bcfdd29b19a2b0f62c77bef18f5bd'),
 'flux-base-4b':('AbstractFramework/flux.2-klein-base-4b-4bit','2c66262de8a65971452eb731c1e65b0838a3ff1d'),
 'qwen-2511':('AbstractFramework/qwen-image-edit-2511-4bit','dbc6d597c1316fc34c0f7726904121a284a69c0b'),
}


def main():
    import argparse
    parser=argparse.ArgumentParser()
    parser.add_argument('--models',nargs='+',choices=PACKAGES,default=list(PACKAGES))
    args=parser.parse_args()
    for name in args.models:
        repo,revision=PACKAGES[name]
        dest=ROOT/'models'/name
        marker=dest/'.complete'
        if marker.exists():
            print(f'{name}: already downloaded.',flush=True)
            continue
        info=HfApi().model_info(repo,revision=revision,files_metadata=True)
        total=sum(f.size or 0 for f in info.siblings)
        existing=sum(p.stat().st_size for p in dest.rglob('*') if p.is_file()) if dest.exists() else 0
        if shutil.disk_usage(ROOT).free < max(0,total-existing)+12*1024**3:
            raise RuntimeError('Insufficient free space to download weights and retain a 12 GiB working reserve.')
        print(f'Downloading {name}: {total/1024**3:.2f} GiB, revision {revision}',flush=True)
        snapshot_download(repo_id=repo,revision=revision,local_dir=dest,max_workers=2)
        missing=[f.rfilename for f in info.siblings if not (dest/f.rfilename).is_file() or (f.size and (dest/f.rfilename).stat().st_size!=f.size)]
        if missing: raise RuntimeError('Incomplete model download: '+', '.join(missing))
        marker.write_text(json.dumps({'repo':repo,'revision':revision,'bytes':total},indent=2))
        print(f'{name}: verified file sizes and ready for local loading.',flush=True)


if __name__=='__main__': main()
