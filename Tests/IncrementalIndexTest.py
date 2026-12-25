"""Check the persisted node index against fresh windows after real renames."""
import os
from pathlib import Path
import random
import tempfile
import types
import unittest

SCRIPT = Path(__file__).resolve().parent.parent / 'Resources' / 'kite_index.py'
STEP = 128*1024
BOM = b'\xef\xbb\xbf'


def load():
    module = types.ModuleType('node')
    exec(compile(SCRIPT.read_bytes(), str(SCRIPT), 'exec'), module.__dict__)
    module.send = lambda _: None
    return module


class IncrementalTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.path = self.root / "记录 '<> .tsv"
        self.cache = self.root / 'cache'
        old = os.environ.get('KITEDESK_INDEX_CACHE')
        if old is None:
            self.addCleanup(os.environ.pop, 'KITEDESK_INDEX_CACHE', None)
        else:
            self.addCleanup(os.environ.__setitem__, 'KITEDESK_INDEX_CACHE', old)
        os.environ['KITEDESK_INDEX_CACHE'] = str(self.cache)
        self.mod = load()

    def request(self, op='window', platform='mac', **fields):
        st = self.path.stat()
        req = dict(path=str(self.path), op=op, platform=platform, offset=0, block=0,
                   mtime=st.st_mtime_ns//10**9, size=st.st_size)
        req.update(fields)
        return self.mod.handle(req)

    def init(self, data):
        self.path.write_bytes(data)
        self.assertFalse(self.request()['cached'])

    def change(self, edits, mode='updated'):
        temp = self.root / 'output'
        diff = []
        with self.path.open('rb') as before, temp.open('w+b', buffering=0) as after:
            old = self.mod.fingerprint(os.fstat(before.fileno()))
            cursor = 0
            for a,b,chunk in edits:
                self.assertTrue(cursor <= a <= b <= old[2])
                after.write(before.read(a-cursor))
                before.seek(b)
                after.write(chunk)
                cursor = b
                diff.append((a,b,len(chunk)))
            after.write(before.read())
            os.replace(temp, self.path)
            result = self.mod.incremental(before,after,str(self.path),diff,original=old)
            self.assertEqual(result['mode'],mode)
            return result['scanned']

    def compare(self, n=6):
        # Build the original 0.14 physical grid in memory, without allowing
        # any subsequent node query to reconstruct the cache.
        size = self.path.stat().st_size
        pages = self.mod.pages_for(size)
        progress = self.mod.Progress(size)
        with self.path.open('rb') as f:
            table = self.mod.build(f,size,pages,progress)
            rebuilt = load()
            def reject(*args):
                raise AssertionError('unexpected full scan')
            rebuilt.build = reject
            self.mod, save = rebuilt, self.mod
            try:
                rng = random.Random(size)
                indexed, = self.cache.glob('*.idx')
                stamp = indexed.stat().st_mtime_ns
                for platform in ['mac','win']:
                    for overlay in ([], [[0,9], [pages-1, 2]] if pages>1 else [[0,3]]):
                        req = dict(platform=platform,edits=overlay)
                        expected = save.Document(f, req, table, progress)
                        for i in set([0,pages-1] + [rng.randrange(pages) for _ in range(n)]):
                            reply = self.request(block=i,**req)
                            self.assertTrue(reply['stored'] and reply['cached'])
                            self.assertEqual(reply['total'],expected.total)
                            for k,v in expected.window(i).items():
                                self.assertEqual(reply[k],v)
                        for line in set([1,expected.total,expected.total+1] +
                                        [rng.randrange(1,expected.total+1) for _ in range(n)]):
                            r = self.request(op='line',line=line,**req)
                            for k,v in expected.line(line).items():
                                self.assertEqual(r[k],v)
                        for word in ('NEW📦', 'Z_NOT_HERE'):
                            for reverse in [False,True]:
                                args = dict(block=rng.randrange(pages),needle=word,offset=4,back=reverse)
                                reply = self.request(op='search',**req,**args)
                                for k,v in expected.search(args).items():
                                    self.assertEqual(reply[k],v)
                self.assertEqual(stamp,indexed.stat().st_mtime_ns)
            finally:
                self.mod = save

    def test_crlf_shifts_and_long_records(self):
        first = b'\r'.join([b'a']*1000)
        self.init(BOM+first+b'\r\n'+('超长数据🔹'*64000).encode()+b'\r\nA\rB\rC'+b'\n'*STEP)
        self.assertLessEqual(self.change([(5,5,b'\n')]),6)
        self.compare()
        p = self.path.read_bytes().index('🔹'.encode(), STEP*4)
        self.assertLessEqual(self.change([(4,6,b'\r'),(p,p+4,'NEW📦'.encode())]), 24)
        self.compare()
        p = self.path.read_bytes().rindex(b'A\rB')+2
        self.change([(0,3,b''),(p,p,b'\n'),(p+4,p+6,b'\r')])
        self.compare()
        self.change([(0,0,BOM),(1,1,b'foo\r\n'*140000)])
        self.compare()
        size = self.path.stat().st_size
        self.change([(3,size-1,b'\n')])
        self.compare()
        self.change([(0,self.path.stat().st_size,b'')])
        self.compare()
        self.change([(0,0,b'foo\r\n'*180000)])
        self.compare()

    def test_random_consecutive_saves(self):
        rng = random.Random(117)
        self.init(b'hello\rtest\r\n'*120000+b'\r')
        for i in range(70):
            size = self.path.stat().st_size
            places = sorted(rng.sample(range(size+1),8))
            edits = []
            for a,b in zip(places[::2],places[1::2]):
                deletion = rng.randint(0,min(b-a,20000))
                insert = rng.randint(0,10000)*rng.choice([b'T\r',b'X\n',b'\n',b'Y\r\n',b'\t'])
                edits.append((a,a+deletion,insert))
            if i%3 == 0:
                edits.append((size,size,b'\n'))
            self.change(edits)
            if i%7 == 0:
                self.compare()
        self.compare()

    def test_nonstandard_state(self):
        self.path.write_bytes(b'abc\r\n'*40000)
        self.change([(4,5,b'')],'missing')
        self.assertFalse(self.cache.exists() and list(self.cache.iterdir()))
        self.request()
        index, = self.cache.iterdir()
        index.write_bytes(b'bad')
        self.change([(0,3,b'x')],'missing')
        self.assertFalse(self.request()['cached'])
        self.cache.chmod(0o755)
        self.assertFalse(self.request()['stored'])
        self.change([(1,1,b'\n')],'temporary')
        warm = self.request(platform='win')
        self.assertTrue(warm['cached'] and not warm['stored'])

    @unittest.skipUnless(os.environ.get('KITE_INDEX_BIG'),'optional 2 GiB sparse fixture')
    def test_big(self):
        # A one-byte insertion shifts every subsequent byte. The untouched
        # middle is sparse so this can run without two physical GiB copies.
        total = (2 << 30)+STEP+100
        with self.path.open('wb') as out:
            out.write(b'X\rY\n')
            out.seek(total-5)
            out.write(b'\nEND!')
        self.request()
        output = self.root/'copy'
        with self.path.open('rb') as before, output.open('w+b') as after:
            old = self.mod.fingerprint(os.fstat(before.fileno()))
            after.write(b'X\r\nY\n')
            after.seek(total-4)
            after.write(b'\nEND!')
            after.flush()
            os.replace(output,self.path)
            result = self.mod.incremental(before,after,str(self.path),[(2,2,1)],original=old)
            self.assertEqual(result['mode'],'updated')
            self.assertLessEqual(result['scanned'],6)
        self.mod = load()
        self.mod.build = lambda *a: self.fail('large file reindexed')
        for platform in ('mac','win'):
            last = self.request('line',platform,line=4)
            self.assertTrue(last['cached'] and last['found'] and last['total']==4)
            self.assertEqual(last['block'], self.mod.pages_for(total+1)-1)
        print('PASS two GiB incremental CRLF insertion;',result['scanned'],'bytes examined')


if __name__ == '__main__':
    unittest.main()
