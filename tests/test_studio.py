import base64
import importlib.util
import io
import json
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path
from unittest.mock import patch
from http.server import ThreadingHTTPServer
from PIL import Image, ImageChops
import sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from imaging import base64_png, composite, protection_mask, decode_image
from server import Store, Studio, Handler
from engines import prompt_for


class PreservationTests(unittest.TestCase):
    def test_face_and_all_unpainted_pixels_are_exact(self):
        original=Image.effect_noise((256,256),80).convert('RGB')
        generated=Image.new('RGB',original.size,'red')
        painted=Image.new('L',original.size,0)
        painted.paste(255,(40,40,220,220))
        mask=protection_mask(painted,original.size,[.25,.2,.3,.3],4)
        final,report=composite(original,generated,mask)
        self.assertTrue(report['protected_pixels_unchanged'])
        self.assertIsNone(ImageChops.difference(original.crop((65,52,140,125)),final.crop((65,52,140,125))).getbbox())
        self.assertEqual(final.getpixel((10,10)),original.getpixel((10,10)))
        self.assertEqual(final.getpixel((180,180)),(255,0,0))

    def test_feather_never_expands_edit_permission(self):
        mask=Image.new('L',(200,200),0);mask.paste(255,(80,80,120,120))
        final=protection_mask(mask,(200,200),[0,0,.1,.1],8)
        self.assertEqual(final.getpixel((79,100)),0)
        self.assertGreater(final.getpixel((90,100)),0)

    def test_invalid_upload_and_face_rejected(self):
        with self.assertRaises(ValueError): decode_image('not a picture')
        with self.assertRaises(ValueError): protection_mask(Image.new('L',(50,50)),(50,50),[.9,.9,.4,.4])


class StoreTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.store=Store(self.tmp.name)
        self.asset=self.store.upload({'name':'test.png','image':base64_png(Image.new('RGB',(256,256),'gray'))})['id']
        self.mask=base64_png(Image.new('L',(256,256),255))

    def tearDown(self):
        self.store.db.close();self.tmp.cleanup()

    def request(self,**kw):
        return {'references':{'person':self.asset},'mode':'clothing','prompt':'Change the shirt to blue.',
                'face_box':[.3,.1,.2,.2],'mask':self.mask,'models':['qwen-2511'],'width':512,'height':768,'seed':42,**kw}

    def test_requires_mask_and_face(self):
        with self.assertRaisesRegex(ValueError,'Mark the face'): self.store.enqueue(self.request(face_box=None))
        with self.assertRaises(ValueError): self.store.enqueue(self.request(mask=None))

    def test_reference_order_and_limit(self):
        req=self.request(references={'pose':self.asset,'person':self.asset,'face':self.asset,'clothing':self.asset})
        with self.assertRaisesRegex(ValueError,'up to 3'): self.store.enqueue(req)
        req['models']=['flux-base-4b']
        jid=self.store.enqueue(req)['ids'][0]
        data=self.store.job(jid)['data']
        self.assertEqual(list(data['references']),['person','face','clothing','pose'])
        self.assertIn('Image 4 is pose only',prompt_for(data))

    def test_multiple_models_snapshot_and_seed(self):
        ids=self.store.enqueue(self.request(models=['qwen-2511','flux-base-4b'],count=2))['ids']
        jobs=[self.store.job(j)['data'] for j in ids]
        self.assertEqual([j['seed'] for j in jobs],[42,43,42,43])
        self.assertEqual([j['steps'] for j in jobs],[40,40,50,50])
        self.assertTrue(all((self.store.root/'jobs'/i/'mask.png').exists() for i in ids))

    def test_restart_marks_interrupted_and_pauses(self):
        jid=self.store.enqueue(self.request())['ids'][0]
        self.store.update(jid,'running');self.store.db.close()
        self.store=Store(self.tmp.name)
        self.assertEqual(self.store.job(jid)['status'],'interrupted')
        self.assertTrue(self.store.get('paused'))

    def test_worker_serial_and_protection(self):
        active=0;peak=0
        def fake_generate(*args):
            nonlocal active,peak
            active+=1;peak=max(peak,active);time.sleep(.03);active-=1
            return Image.new('RGB',(256,256),'blue')
        ids=self.store.enqueue(self.request(count=2))['ids']
        with patch('server.generate',fake_generate):
            worker=Studio(self.store);self.store.set('paused',False)
            deadline=time.time()+5
            while time.time()<deadline and any(self.store.job(i)['status']!='completed' for i in ids):time.sleep(.05)
            worker.stop.set();worker.thread.join(2)
        self.assertEqual(peak,1)
        for i in ids:
            self.assertEqual(self.store.job(i)['status'],'completed')
            self.assertTrue(self.store.job(i)['result']['protected_pixels_unchanged'])


class SecurityTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.store=Store(self.tmp.name)
        self.server=ThreadingHTTPServer(('127.0.0.1',0),Handler)
        self.server.token='test-token';self.server.studio=Studio(self.store)
        self.thread=threading.Thread(target=self.server.serve_forever,daemon=True);self.thread.start()
        self.url=f'http://127.0.0.1:{self.server.server_port}'
        self.opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def tearDown(self):
        self.server.shutdown();self.server.server_close();self.server.studio.stop.set();self.server.studio.thread.join(2)
        self.store.db.close();self.tmp.cleanup()

    def test_rejects_cross_origin_and_bad_host(self):
        for headers in ({'Origin':'https://evil.example'},{'Host':'evil.example'}):
            with self.assertRaises(urllib.error.HTTPError) as exc:self.opener.open(urllib.request.Request(self.url+'/api/state',headers=headers))
            self.assertEqual(exc.exception.code,403)

    def test_csrf_and_csp(self):
        with self.assertRaises(urllib.error.HTTPError) as exc:
            self.opener.open(urllib.request.Request(self.url+'/api/queue',data=b'{"paused":false}',headers={'Content-Type':'application/json'}))
        self.assertEqual(exc.exception.code,403)
        r=self.opener.open(self.url+'/')
        self.assertIn("connect-src 'self'",r.headers['Content-Security-Policy'])
        self.assertNotIn('Access-Control-Allow-Origin',r.headers)


if __name__=='__main__': unittest.main()
