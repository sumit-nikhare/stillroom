"""Independent MLX-Gen worker. Requires locally installed MLX-Gen and complete local weights.

Network connections and DNS are denied before importing third-party model code.
"""
import json
import os
import sys

for key in ('HF_HUB_OFFLINE','TRANSFORMERS_OFFLINE','HF_HUB_DISABLE_TELEMETRY','DO_NOT_TRACK'):
    os.environ[key]='1'


def offline_guard(event,args):
    if event in ('socket.connect','socket.connect_ex','socket.getaddrinfo','socket.gethostbyname','socket.sendto'):
        raise RuntimeError('Stillroom inference is offline: network access denied.')


sys.addaudithook(offline_guard)


def run(spec):
    if not os.path.isdir(spec['model_path']):
        raise ValueError('Complete local model weights are required.')
    from mflux.cli.mlx_gen import main
    args=['mlxgen','generate','--model',spec['model_path'],'--base-model',spec['model'],
          '--images',*spec['references'],'--prompt',spec['prompt'],
          '--width',str(spec['width']),'--height',str(spec['height']),
          '--steps',str(spec['steps']),'--seed',str(spec['seed']),
          '--guidance',str(spec['guidance']),'--output',spec['output'],
          '--low-ram','--mlx-cache-limit-gb','1','--json-events']
    # Native masked route takes exactly one image. Multiple references are all
    # retained on the multi-reference route, followed by our bounded composite.
    if spec.get('mask') and len(spec['references'])==1:
        args+=['--mask-path',spec['mask']]
    else:
        args+=['--i2i-mode','multi-reference' if len(spec['references'])>1 else 'edit']
    sys.argv=args
    main()


if __name__=='__main__':
    run(json.loads(open(sys.argv[1]).read()))
