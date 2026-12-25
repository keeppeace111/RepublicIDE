"""Exercise save frames in the bundled, unmodified Python helper."""
import base64, hashlib, json, os, stat, struct, subprocess, sys, tempfile, unittest
from pathlib import Path

RES = Path(__file__).resolve().parent.parent / 'Resources'
SOURCE = '\n'.join((RES / name).read_text(encoding='utf8') for name in ('kite_save.py','kite_index.py'))


class Merge(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.path = self.root / "test '文件\n 1.tsv"
        self.original = (b'\xef\xbb\xbfheader\tvalue\r\n'+b'line\t000123\r\n'*251000+b'final')
        self.path.write_bytes(self.original)
        self.path.chmod(0o640)
        self.tx = self.version = ''
        self.process = None
        self.start()
        self.addCleanup(self.stop)

    def start(self):
        env = dict(os.environ, KITEDESK_INDEX_CACHE=str(self.root / 'idx'))
        self.process = subprocess.Popen([sys.executable, '-I','-u','-c',SOURCE],
            env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE)

    def stop(self):
        if self.process:
            self.process.stdin.close()
            self.process.wait(timeout=10)
            self.process.stdout.close()
            self.process = None

    def ask(self, op, **fields):
        st = self.path.stat()
        args = dict(op=op,path=str(self.path),size=st.st_size,mtime=st.st_mtime_ns//10**9,
                    id=self.version,platform='mac',tx=self.tx)
        args.update(fields)
        data = json.dumps(args).encode()
        p = self.process
        p.stdin.write(struct.pack('>I',len(data))+data)
        p.stdin.flush()
        while True:
            n, = struct.unpack('>I',p.stdout.read(4))
            self.assertLessEqual(n,1048576)
            r = json.loads(p.stdout.read(n))
            if 'progress' not in r:
                return r

    def begin(self,delta=0):
        self.tx = self.ask('saveBegin',newSize=len(self.original)+delta)['tx']

    def patch(self,edits,wrong=False):
        old = self.original[:131072]
        h = hashlib.sha256(old).hexdigest()
        return self.ask('savePart',at=0,end=len(old),sha='no' if wrong else h,
                        changes=[[a,b,base64.b64encode(t).decode()] for a,b,t in edits])

    def clean(self):
        self.assertFalse(list(self.root.glob('.kitedesk-*.part')))

    def test_sparse(self):
        first = self.ask('window',block=8)
        self.version = first['id']
        changes = [(18,18,b'\n'), (1008,1012,b''),(60100,60101,b'B')]
        new = self.original
        for a,b,t in reversed(changes):
            new = new[:a]+t+new[b:]
        self.begin(len(new)-len(self.original))
        self.assertTrue(self.patch(changes)['ok'])
        self.assertTrue(self.ask('saveReady')['ok'])
        self.assertEqual(self.path.read_bytes(),self.original)
        r = self.ask('saveCommit')
        self.assertEqual((r['mode'],r['uploaded']),('updated',2))
        self.assertLess(r['scanned'],64)
        self.assertEqual(self.path.read_bytes(),new)
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode),0o640)
        self.assertFalse(self.ask('saveCommit')['ok'])
        self.version = r['id']
        self.stop(); self.start()
        check = self.ask('line',platform='win',line=16)
        self.assertTrue(check['cached'])
        self.assertEqual(check['total'],new.count(b'\n')+1)
        self.clean()

    def test_abort_and_eof(self):
        for disconnect in (False,True):
            self.begin()
            self.assertTrue(self.patch([(66,67,b'!')])['ok'])
            self.assertTrue(self.ask('saveReady')['ok'])
            if disconnect:self.stop()
            else:self.assertTrue(self.ask('saveAbort')['ok'])
            self.assertEqual(self.path.read_bytes(),self.original)
            self.clean()

    def test_conflict(self):
        self.begin()
        self.assertTrue(self.patch([(33,34,b'K')])['ok'])
        self.assertTrue(self.ask('saveReady')['ok'])
        mtime = self.path.stat().st_mtime_ns
        alternative = self.original[:-4]+b'abcd'
        self.path.write_bytes(alternative)
        os.utime(self.path, ns=(mtime,mtime))
        self.assertEqual(self.ask('saveCommit')['error'],'changed')
        self.assertEqual(self.path.read_bytes(),alternative)
        self.clean()

    def test_bad_patch(self):
        self.begin()
        self.assertEqual(self.patch([(5,6,b't')],True)['error'],'changed')
        self.begin()
        self.assertFalse(self.patch([(100,102,b'zz'),(60,61,b'x')])['ok'])
        self.begin(33)
        self.assertFalse(self.ask('saveReady')['ok'])
        self.assertEqual(self.path.read_bytes(),self.original)
        self.clean()

    def test_missing_and_replaced(self):
        self.begin()
        self.assertTrue(self.patch([(300,301,b'z')])['ok'])
        self.assertTrue(self.ask('saveReady')['ok'])
        self.assertEqual(self.ask('saveCommit')['mode'],'missing')
        self.assertFalse(list((self.root/'idx').glob('*.idx')))
        dest = self.path.with_name('new name')
        self.path.rename(dest)
        self.path.symlink_to(dest)
        self.assertEqual(self.ask('saveBegin',newSize=len(self.original))['error'],'changed')
        self.clean()


if __name__ == '__main__':
    unittest.main()
