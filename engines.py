"""Explicit local-only inference adapters. No downloads and no fallback."""
import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path
from PIL import Image

MODELS = [
    {'id':'qwen-2511', 'name':'Qwen Image Edit 2511', 'short':'Qwen 2511',
     'mlx_alias':'qwen-image-edit-2511',
     'steps':40, 'guidance':4.0, 'max_refs':3, 'license':'Apache 2.0',
     'note':'Mixed 4/8-bit Apple MLX weights, including a quantized text encoder. Memory fit on 16 GB must be benchmarked.'},
    {'id':'flux-base-4b', 'name':'FLUX.2 Klein Base 4B', 'short':'FLUX Base 4B',
     'mlx_alias':'flux2-klein-base-4b',
     'steps':50, 'guidance':4.0, 'max_refs':4, 'license':'Apache 2.0',
     'note':'Undistilled alternative for comparison. More steps do not guarantee better identity preservation.'},
    {'id':'flux-4b', 'name':'FLUX.2 Klein 4B', 'short':'FLUX 4B',
     'mlx_alias':'flux2-klein-4b',
     'steps':4, 'guidance':1.0, 'max_refs':4, 'license':'Apache 2.0',
     'note':'Distilled alternative. Compare likeness against Base rather than assuming slower is better.'},
]
CATALOG = {m['id']:m for m in MODELS}


def check_engine(settings):
    python = Path(settings['mlx_python']).expanduser()
    ready = python.is_file() and os.access(python, os.X_OK)
    available = {m['id']: (Path(settings['mlx_models'].get(m['id'], '')).is_absolute() and
                           (Path(settings['mlx_models'].get(m['id'], '')) / '.complete').is_file())
                 for m in MODELS}
    return {'ready': ready and any(available.values()), 'models': available,
            'message': 'Independent local MLX engine. Model readiness shown below.',
            'max_refs': 3, 'cancellable': True}


def prompt_for(job):
    refs=job['references']
    labels={'person':'the original person: identity, body build and proportions',
            'face':'the same person’s facial identity only',
            'clothing':'clothing only; do not copy the wearer’s identity or body',
            'pose':'pose only; do not copy the subject’s identity or body build'}
    parts=[f'Image {i+1} is {labels[role]}.' for i,role in enumerate(refs)]
    if job['mode']=='clothing':
        parts.append('Edit Image 1. Keep the same pose, head angle, body silhouette, shoulder width, limb proportions, skin tone, hairstyle, framing, lighting and background. Only change the requested clothing. Do not beautify, slim, reshape or change the person.')
    else:
        parts.append('Use the person in Image 1. Preserve facial identity, apparent age, skin tone, body build, shoulder width and limb proportions while making the requested pose and clothing changes. Do not beautify or reshape the person.')
        if job.get('keep_head',True):
            parts.append('Keep the original head angle and facial expression.')
    parts.append(job['prompt'])
    return '\n'.join(parts)


def generate(job, directory, asset_path, settings, cancelled, progress):
    model=CATALOG[job['model']]
    refs=[asset_path(a) for a in job['references'].values()]
    prompt=prompt_for(job)
    python=Path(settings['mlx_python']).expanduser()
    model_path=Path(settings.get('mlx_models',{}).get(job['model'],'')).expanduser()
    if not model_path.is_absolute() or not (model_path/'.complete').is_file():
        raise ValueError('Model download is not complete. Finish the separate model installer before starting this job. Generation cannot download files.')
    spec={'model':model['mlx_alias'],'model_path':str(model_path),'prompt':prompt,
          'references':[str(p) for p in refs],'width':job['width'],'height':job['height'],
          'steps':job['steps'],'guidance':job['guidance'],'seed':job['seed'],
          'output':str(directory/'raw.png'), 'mode':job['mode'],
          'mask':str(directory/'mask.png') if job['mode']=='clothing' else None}
    specpath=directory/'worker-input.json'
    specpath.write_text(json.dumps(spec))
    env=os.environ.copy()
    env.update({'HF_HUB_OFFLINE':'1','TRANSFORMERS_OFFLINE':'1','HF_HUB_DISABLE_TELEMETRY':'1',
                'DO_NOT_TRACK':'1','TOKENIZERS_PARALLELISM':'false'})
    progress('Loading the local MLX model. One model runs at a time.')
    command=[str(python),str(Path(__file__).with_name('mlx_worker.py')),str(specpath)]
    if sys.platform=='darwin' and Path('/usr/bin/sandbox-exec').exists():
        command=['/usr/bin/sandbox-exec','-p','(version 1) (allow default) (deny network*)',*command]
    with (directory/'worker.log').open('w') as log:
        process=subprocess.Popen(command,
                                 stdout=log,stderr=log,env=env,start_new_session=True)
        last_message=''
        last_check=0
        while process.poll() is None:
            if cancelled():
                os.killpg(process.pid,signal.SIGTERM)
                try: process.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid,signal.SIGKILL)
                    process.wait()
                raise InterruptedError('Local worker stopped.')
            if time.monotonic()-last_check>2:
                last_check=time.monotonic()
                try:
                    tail=(directory/'worker.log').read_text(errors='replace')[-20000:]
                    for line in reversed(tail.splitlines()):
                        if not line.startswith('{'): continue
                        event=json.loads(line)
                        step=event.get('step',event.get('current_step'))
                        total=event.get('total_steps',job['steps'])
                        if step is not None:
                            message=f'Generating locally · step {step} of {total}'
                            if message!=last_message: progress(message);last_message=message
                            break
                except (OSError,ValueError): pass
            time.sleep(.25)
        if process.returncode:
            # Logs stay on disk; don't expose prompts or arbitrary traceback HTML to the browser.
            raise ValueError('MLX worker failed. Check this job’s local worker.log. Nothing was sent online.')
    if not (directory/'raw.png').is_file():
        raise ValueError('The local worker did not produce an image.')
    return Image.open(directory/'raw.png').convert('RGB')
