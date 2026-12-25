#!/usr/bin/env python3
"""Stillroom: a loopback-only, offline portrait editing workspace."""
import argparse
import hmac
import json
import mimetypes
import os
import secrets
import shutil
import sqlite3
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse
from PIL import Image
from engines import CATALOG, MODELS, check_engine, generate, prompt_for
from imaging import decode_image, face_rect, png_bytes, protection_mask, composite

ROOT = Path(__file__).resolve().parent
ROLES = ('person','face','clothing','pose')


class Store:
    def __init__(self, root):
        self.root=Path(root).resolve()
        self.root.mkdir(parents=True,exist_ok=True)
        os.chmod(self.root,0o700)
        for name in ('assets','jobs'):
            (self.root/name).mkdir(exist_ok=True)
        self.lock=threading.RLock()
        self.db=sqlite3.connect(self.root/'studio.sqlite',check_same_thread=False)
        self.db.row_factory=sqlite3.Row
        self.db.executescript('''
          PRAGMA journal_mode=WAL;
          CREATE TABLE IF NOT EXISTS assets(id TEXT PRIMARY KEY, name TEXT, width INT, height INT);
          CREATE TABLE IF NOT EXISTS profiles(id TEXT PRIMARY KEY, name TEXT, data TEXT);
          CREATE TABLE IF NOT EXISTS jobs(id TEXT PRIMARY KEY, data TEXT, status TEXT, message TEXT,
              created REAL, position REAL, result TEXT, review TEXT);
          CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, data TEXT);
        ''')
        self.db.execute("UPDATE jobs SET status='interrupted',message='App restarted. Retry this job to generate again.' WHERE status IN ('running','cancelling')")
        self.db.commit()
        self.set('paused',True)

    def get(self,key,default=None):
        with self.lock:
            row=self.db.execute('SELECT data FROM settings WHERE key=?',(key,)).fetchone()
        return json.loads(row[0]) if row else default

    def set(self,key,value):
        with self.lock:
            self.db.execute('INSERT OR REPLACE INTO settings VALUES (?,?)',(key,json.dumps(value)))
            self.db.commit()

    def settings(self):
        defaults={'mlx_python':str(ROOT/'.venv/bin/python'),
                  'mlx_models':{m['id']:str(ROOT/'models'/m['id']) for m in MODELS}}
        return self.get('engine',defaults)

    def asset(self,aid):
        with self.lock:
            row=self.db.execute('SELECT * FROM assets WHERE id=?',(aid,)).fetchone()
        if not row: raise ValueError('Reference image no longer exists.')
        return self.root/'assets'/f'{row["id"]}.png'

    def upload(self,data):
        im=decode_image(data.get('image'))
        aid=uuid.uuid4().hex
        name=str(data.get('name','Reference'))[:120]
        im.save(self.root/'assets'/f'{aid}.png','PNG')
        with self.lock:
            self.db.execute('INSERT INTO assets VALUES (?,?,?,?)',(aid,name,im.width,im.height))
            self.db.commit()
        return {'id':aid,'name':name,'width':im.width,'height':im.height}

    def jobs(self):
        with self.lock:
            rows=self.db.execute('SELECT * FROM jobs ORDER BY position,created').fetchall()
        return [self.job_json(r) for r in rows]

    @staticmethod
    def job_json(row):
        d=dict(row)
        for k in ('data','result','review'):
            d[k]=json.loads(d[k]) if d[k] else None
        return d

    def job(self,jid):
        with self.lock:
            r=self.db.execute('SELECT * FROM jobs WHERE id=?',(jid,)).fetchone()
        if not r: raise ValueError('Job not found.')
        return self.job_json(r)

    def update(self,jid,status,message='',result=None):
        with self.lock:
            self.db.execute('UPDATE jobs SET status=?,message=?,result=COALESCE(?,result) WHERE id=?',
                (status,message,json.dumps(result) if result is not None else None,jid))
            self.db.commit()

    def enqueue(self,data):
        refs=data.get('references',{})
        if not isinstance(refs,dict) or 'person' not in refs or any(k not in ROLES for k in refs):
            raise ValueError('Import a person reference first.')
        refs={k:refs[k] for k in ROLES if refs.get(k)}
        for aid in refs.values(): self.asset(aid)
        mode=data.get('mode')
        if mode not in ('clothing','pose'): raise ValueError('Choose an editing mode.')
        prompt=str(data.get('prompt','')).strip()
        if not 5<=len(prompt)<=4000: raise ValueError('Describe the clothing or pose change (5–4000 characters).')
        models=data.get('models',[])
        if not isinstance(models,list) or not models or len(models)>3 or len(set(models))!=len(models) or any(m not in CATALOG for m in models):
            raise ValueError('Choose one or more supported models.')
        width,height=int(data.get('width',768)),int(data.get('height',1024))
        if width%64 or height%64 or not 256<=width<=1152 or not 256<=height<=1152 or width*height>1_032_192:
            raise ValueError('Use multiples of 64 between 256 and 1152, up to 896 × 1152 total pixels on this memory profile.')
        seed=int(data.get('seed',42))
        if not 0<=seed<=4294967295: raise ValueError('Seed must be between 0 and 4294967295.')
        count=int(data.get('count',1))
        if not 1<=count<=4: raise ValueError('Choose one to four candidates per model.')
        person=Image.open(self.asset(refs['person'])).convert('RGB')
        box=data.get('face_box')
        if box: face_rect(box,person.size)
        mask=None
        if mode=='clothing':
            if not box: raise ValueError('Mark the face region to protect it before clothing edits.')
            mask=protection_mask(decode_image(data.get('mask'),mask=True),person.size,box,2)
            if not mask.getbbox(): raise ValueError('Paint the clothing area to edit. The face remains protected.')
        settings=self.settings()
        for m in models:
            if len(refs)>CATALOG[m]['max_refs']:
                raise ValueError(f'{CATALOG[m]["name"]} supports up to {CATALOG[m]["max_refs"]} references in this adapter. Remove one optional reference; none will be silently ignored.')
        if shutil.disk_usage(self.root).free < 2*1024**3:
            raise ValueError('Less than 2 GB free. Free storage before adding jobs.')
        ids=[]
        for m in models:
            for n in range(count):
                jid=uuid.uuid4().hex
                d=self.root/'jobs'/jid
                d.mkdir()
                model=CATALOG[m]
                overrides=data.get('overrides',{}).get(m,{})
                steps=int(overrides.get('steps',model['steps']))
                guidance=float(overrides.get('guidance',model['guidance']))
                if not 1<=steps<=80 or not 1<=guidance<=8: raise ValueError('Steps must be 1–80 and guidance 1–8.')
                if m=='flux-4b' and guidance!=1: raise ValueError('Distilled FLUX requires guidance 1.')
                job={'references':refs,'mode':mode,'prompt':prompt,'model':m,
                     'width':width,'height':height,'seed':(seed+n)%4294967296,
                     'steps':steps,'guidance':guidance,'face_box':box,
                     'keep_head':bool(data.get('keep_head',True)),
                     'engine_settings':settings,'created':time.time()}
                if mask: mask.save(d/'mask.png')
                (d/'recipe.json').write_text(json.dumps({**job,'compiled_prompt':prompt_for(job)},indent=2))
                with self.lock:
                    self.db.execute('INSERT INTO jobs VALUES (?,?,?,?,?,?,?,?)',
                      (jid,json.dumps(job),'queued','Waiting in the local queue.',time.time(),time.time(),None,None))
                    self.db.commit()
                ids.append(jid)
        return {'ids':ids}

    def profiles(self):
        with self.lock:
            rows=self.db.execute('SELECT * FROM profiles ORDER BY name').fetchall()
        return [{**dict(r),'data':json.loads(r['data'])} for r in rows]


class Studio:
    def __init__(self,store):
        self.store=store
        self.stop=threading.Event()
        self.thread=threading.Thread(target=self.work,daemon=True)
        self.thread.start()

    def work(self):
        while not self.stop.wait(.4):
            if self.store.get('paused',True): continue
            job=next((j for j in self.store.jobs() if j['status']=='queued'),None)
            if not job: continue
            jid=job['id']
            self.store.update(jid,'running','Preparing references…')
            def cancelled(): return self.stop.is_set() or self.store.job(jid)['status']=='cancelling'
            def progress(msg):
                if not cancelled(): self.store.update(jid,'running',msg)
            try:
                data=job['data']
                directory=self.store.root/'jobs'/jid
                result=generate(data,directory,self.store.asset,data['engine_settings'],cancelled,progress)
                if cancelled(): raise InterruptedError('Cancelled.')
                progress('Checking protected pixels and saving lossless output…')
                original=Image.open(self.store.asset(data['references']['person'])).convert('RGB')
                if data['mode']=='clothing':
                    result,report=composite(original,result,Image.open(directory/'mask.png'))
                    if not report['protected_pixels_unchanged']: raise ValueError('Protected-pixel verification failed; result withheld.')
                else:
                    report={'protected_pixels_unchanged':None,'scope':'Pose edit: identity and body proportions require visual review.'}
                result.save(directory/'result.png')
                if data.get('face_box'):
                    original.crop(face_rect(data['face_box'],original.size)).save(directory/'face-original.png')
                    result.crop(face_rect(data['face_box'],result.size)).save(directory/'face-result.png')
                if cancelled(): raise InterruptedError('Cancelled.')
                self.store.update(jid,'completed','Ready for your review.',report)
            except InterruptedError as exc:
                self.store.update(jid,'cancelled',str(exc))
            except Exception as exc:
                self.store.update(jid,'failed',str(exc)[:700])


class Handler(BaseHTTPRequestHandler):
    server_version='Stillroom/0.1'

    def log_message(self,*args): pass

    @property
    def store(self): return self.server.studio.store

    def secure(self,mutation=False):
        allowed={f'127.0.0.1:{self.server.server_port}',f'localhost:{self.server.server_port}'}
        if self.headers.get('Host') not in allowed:
            raise PermissionError('Only localhost access is allowed.')
        origin=self.headers.get('Origin')
        if origin and origin not in {f'http://{h}' for h in allowed}:
            raise PermissionError('Cross-site requests are not allowed.')
        if self.headers.get('Sec-Fetch-Site')=='cross-site':
            raise PermissionError('Cross-site requests are not allowed.')
        if mutation and not hmac.compare_digest(self.headers.get('X-Studio-Token',''),self.server.token):
            raise PermissionError('Refresh this local app before making changes.')

    def send(self,body,status=200,ctype='application/json',download=None):
        if isinstance(body,(dict,list)): body=json.dumps(body).encode()
        if isinstance(body,str): body=body.encode()
        self.send_response(status)
        self.send_header('Content-Type',ctype)
        self.send_header('Content-Length',str(len(body)))
        self.send_header('Cache-Control','no-store')
        self.send_header('X-Content-Type-Options','nosniff')
        self.send_header('Referrer-Policy','no-referrer')
        self.send_header('Cross-Origin-Resource-Policy','same-origin')
        self.send_header('Content-Security-Policy',"default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; connect-src 'self'; font-src 'self'; object-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'")
        if download: self.send_header('Content-Disposition',f'attachment; filename="{download}"')
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        try:
            self.secure()
            path=urlparse(self.path).path
            if path=='/api/state':
                assets=[]
                with self.store.lock:
                    assets=[dict(r) for r in self.store.db.execute('SELECT * FROM assets')]
                return self.send({'token':self.server.token,'models':MODELS,'settings':self.store.settings(),
                    'jobs':self.store.jobs(),'profiles':self.store.profiles(),'assets':assets,
                    'paused':self.store.get('paused',True),'disk_free_gb':round(shutil.disk_usage(self.store.root).free/1024**3,1),
                    'storage':str(self.store.root)})
            if path=='/api/health': return self.send(check_engine(self.store.settings()))
            if path.startswith('/assets/'):
                aid=path.split('/')[-1].removesuffix('.png')
                return self.send(self.store.asset(aid).read_bytes(),ctype='image/png')
            if path.startswith('/jobs/'):
                parts=path.split('/')
                if len(parts)!=4: raise ValueError('Invalid file.')
                _,_,jid,filename=parts
                self.store.job(jid)
                allowed={'result.png','mask.png','face-original.png','face-result.png','recipe.json'}
                if filename not in allowed: raise ValueError('File not available.')
                p=self.store.root/'jobs'/jid/filename
                if not p.is_file(): return self.send({'error':'File is not ready.'},404)
                return self.send(p.read_bytes(),ctype='application/json' if filename.endswith('.json') else 'image/png',
                    download=f'stillroom-{jid[:8]}-{filename}' if 'download' in urlparse(self.path).query else None)
            static={'/':'index.html','/app.js':'app.js','/styles.css':'styles.css','/icon.svg':'icon.svg'}
            if path in static:
                p=ROOT/'static'/static[path]
                return self.send(p.read_bytes(),ctype=mimetypes.guess_type(str(p))[0] or 'text/plain')
            self.send({'error':'Not found'},404)
        except PermissionError as exc: self.send({'error':str(exc)},403)
        except (ValueError,FileNotFoundError) as exc: self.send({'error':str(exc)},400)

    def do_POST(self):
        try:
            self.secure(mutation=True)
            if self.headers.get('Content-Type','').split(';')[0]!='application/json':
                raise ValueError('JSON is required.')
            size=int(self.headers.get('Content-Length',0))
            if not 0<size<=30*1024*1024: raise ValueError('Request is too large or empty.')
            data=json.loads(self.rfile.read(size))
            path=urlparse(self.path).path
            if path=='/api/assets': return self.send(self.store.upload(data))
            if path=='/api/jobs': return self.send(self.store.enqueue(data))
            if path=='/api/draft':
                self.store.set('draft',data)
                return self.send({'saved':True})
            if path=='/api/queue':
                self.store.set('paused',bool(data.get('paused',True)))
                return self.send({'paused':self.store.get('paused')})
            if path=='/api/settings':
                python=str(data.get('mlx_python',''))
                if not Path(python).is_absolute(): raise ValueError('Python path must be absolute.')
                paths=data.get('mlx_models',{})
                if not isinstance(paths,dict) or any(k not in CATALOG for k in paths): raise ValueError('Unknown model.')
                if any(not Path(v).is_absolute() for v in paths.values()): raise ValueError('Model paths must be absolute.')
                self.store.set('engine',{'mlx_python':python,'mlx_models':paths})
                return self.send({'saved':True})
            if path=='/api/profiles':
                name=str(data.get('name','')).strip()[:80]
                if not name: raise ValueError('Give this person profile a name.')
                refs={k:v for k,v in data.get('references',{}).items() if k in ('person','face') and v}
                if 'person' not in refs: raise ValueError('Import a person first.')
                for v in refs.values(): self.store.asset(v)
                pid=uuid.uuid4().hex
                with self.store.lock:
                    self.store.db.execute('INSERT INTO profiles VALUES (?,?,?)',(pid,name,json.dumps({'references':refs,'face_box':data.get('face_box')})))
                    self.store.db.commit()
                return self.send({'id':pid})
            if path=='/api/job-action':
                jid=data.get('id')
                job=self.store.job(jid)
                action=data.get('action')
                if action=='cancel':
                    if job['status']=='queued': self.store.update(jid,'cancelled','Cancelled before generation.')
                    elif job['status']=='running': self.store.update(jid,'cancelling','Stopping the local worker…')
                elif action=='retry':
                    if job['status'] not in ('failed','cancelled','interrupted'): raise ValueError('Only stopped jobs can be retried.')
                    job['data']['engine_settings']=self.store.settings()
                    with self.store.lock:
                        self.store.db.execute('UPDATE jobs SET data=?,result=NULL WHERE id=?',(json.dumps(job['data']),jid))
                        self.store.db.commit()
                    self.store.update(jid,'queued','Ready to retry with current engine paths.')
                elif action=='first':
                    if job['status']!='queued': raise ValueError('Only queued jobs can be reordered.')
                    with self.store.lock:
                        minimum=self.store.db.execute('SELECT MIN(position) FROM jobs').fetchone()[0] or time.time()
                        self.store.db.execute('UPDATE jobs SET position=? WHERE id=?',(minimum-1,jid))
                        self.store.db.commit()
                elif action=='review':
                    verdict=data.get('verdict')
                    if job['status']!='completed' or verdict not in ('accepted','rejected','unreviewed'): raise ValueError('Invalid review.')
                    review={'verdict':verdict,'notes':str(data.get('notes',''))[:2000]}
                    with self.store.lock:
                        self.store.db.execute('UPDATE jobs SET review=? WHERE id=?',(json.dumps(review),jid))
                        self.store.db.commit()
                else: raise ValueError('Unknown action.')
                return self.send({'ok':True})
            self.send({'error':'Not found'},404)
        except PermissionError as exc: self.send({'error':str(exc)},403)
        except (ValueError,TypeError,KeyError,OverflowError) as exc: self.send({'error':str(exc)},400)
        except Exception:
            self.send({'error':'Local operation failed. Your original files are unchanged.'},500)


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--port',type=int,default=8765)
    parser.add_argument('--data-dir',default=str(ROOT/'data'))
    args=parser.parse_args()
    os.umask(0o077)
    store=Store(args.data_dir)
    server=ThreadingHTTPServer(('127.0.0.1',args.port),Handler)
    server.token=secrets.token_urlsafe(32)
    server.studio=Studio(store)
    print(f'Stillroom is local: http://127.0.0.1:{args.port}',flush=True)
    print(f'Private project storage: {store.root}',flush=True)
    try: server.serve_forever()
    except KeyboardInterrupt: pass
    finally:
        server.studio.stop.set()
        server.studio.thread.join(timeout=12)
        server.server_close()


if __name__=='__main__': main()
