"""Exercise the actual Python-over-SSH framing against local temporary files."""
import json
import os
from pathlib import Path
import stat
import struct
import subprocess
import sys
import tempfile
import unittest

SOURCE = (Path(__file__).resolve().parent.parent/'Resources'/'kite_index.py').read_text(encoding='utf-8')
STEP = 131072
BOM = b'\xef\xbb\xbf'


def breaks(data):
    return data.replace(b'\r\n', b'\n').replace(b'\r', b'\n').count(b'\n')


def utf16(data, platform):
    text = data.decode('utf-8')
    if platform == 'win':
        text = text.replace('\r\n', '\n').replace('\r', '\n')
    return len(text.encode('utf-16-le'))//2


def boundaries(data, platform):
    """Slow direct reference implementation of both native boundary rules."""
    pages = max(1, len(data)//STEP + (len(data) % STEP > STEP//2+4))
    result = [(3 if platform == 'mac' and data.startswith(BOM) else 0, False)]

    def eol(i):
        return data[i-1] == 10 or (data[i-1] == 13 and data[i] != 10)

    for page in range(1, pages):
        origin = page*STEP
        limit = origin + STEP//2
        back = 49152 if platform == 'mac' else 32768
        if platform == 'mac' and data[limit-1:limit+1] == b'\r\n':
            limit += 1
        end = next((i for i in range(origin, limit+1) if eol(i)), None)
        if end is None:
            end = next((i for i in range(origin-1, origin-back-1, -1) if eol(i)), None)
        split = end is None
        if split:
            end = origin
            while data[end] & 192 == 128:
                end += 1
        result.append((end, split))
    return result + [(len(data), False)]


class Wire:
    def __init__(self, cache):
        env = dict(os.environ, KITEDESK_INDEX_CACHE=str(cache))
        self.proc = subprocess.Popen([sys.executable, '-I', '-u', '-c', SOURCE],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
        self.received = 0
        self.progress = []

    def close(self):
        if self.proc.stdin.closed:
            return
        self.proc.stdin.close()
        self.proc.wait(timeout=6)
        self.proc.stdout.close()
        stderr = self.proc.stderr.read()
        self.proc.stderr.close()
        if self.proc.returncode or stderr:
            raise AssertionError(stderr)

    def request(self, path, platform='mac', op='window', **args):
        st = path.stat()
        request = dict(path=str(path), op=op, size=st.st_size, mtime=st.st_mtime_ns//1000000000,
                       platform=platform, block=0, offset=0, back=False)
        request.update(args)
        data = json.dumps(request).encode('utf-8')
        self.proc.stdin.write(struct.pack('>I',len(data))+data)
        self.proc.stdin.flush()
        self.progress.clear()
        while True:
            header = self.proc.stdout.read(4)
            if len(header) != 4:
                raise RuntimeError(self.proc.stderr.read())
            length = struct.unpack('>I', header)[0]
            if length > 4096:
                raise AssertionError('unexpected bulk data')
            self.received += length+4
            reply = json.loads(self.proc.stdout.read(length).decode('ascii'))
            if 'progress' not in reply:
                return reply
            self.progress.append(reply['progress'])


class HelperTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.path = self.root/'记录\n "(路径) $foo \' ;.tsv'
        self.cache = self.root/'cache'
        self.server = self.worker()

    def worker(self):
        server = Wire(self.cache)
        self.addCleanup(server.close)
        return server

    def query(self, *args, **kwargs):
        result = self.server.request(self.path, *args, **kwargs)
        self.assertTrue(result['ok'], result)
        return result

    def test_layout(self):
        for size in (0,1,STEP+65540,STEP+65541,STEP*4+200):
            data = b'a'*size
            self.path.write_bytes(data)
            for platform in ['mac', 'win']:
                self.check_bounds(data, platform)
        # CR at the last lookahead byte, line break 40 KiB behind
        # nominal position, multibyte split, CRLF on nominal byte.
        b = bytearray(b'x'*(STEP*5+112))
        for pos, raw in [(0,BOM), (STEP-40961,b'\n'), (STEP+65535,b'\r\n'),
                         (STEP*2-40001,b'\n'), (STEP*3-1,'😅'.encode()), (STEP*4-1,b'\r\n')]:
            b[pos:pos+len(raw)] = raw
        self.path.write_bytes(b)
        for platform in ['mac','win']:
            self.check_bounds(b, platform)
            marks = boundaries(b, platform)
            for line, start in enumerate([3]+[i+1 for i,x in enumerate(b) if x==10],1):
                response = self.query(platform,'line',line=line)
                i = response['block']
                self.assertLessEqual(marks[i][0], start)
                self.assertLess(start, marks[i+1][0])
                self.assertEqual(response['lineInBlock'], breaks(b[marks[i][0]:start]))

    def check_bounds(self, data, platform):
        marks = boundaries(data, platform)
        for i in range(len(marks)-1):
            result = self.query(platform, block=i)
            indices = range(max(0,i-1),min(i+2,len(marks)-1))
            self.assertEqual(result['bounds'],[[marks[j][0],marks[j+1][0],marks[j][1],marks[j+1][1]] for j in indices])
            self.assertEqual(result['first'], breaks(data[:result['bounds'][0][0]])+1)

    def test_search(self):
        data = BOM+('汉字🔹\r\nAA\rBB\nCC\r\n'*24000).encode()+b'xyz'
        self.path.write_bytes(data)
        for platform in ('win','mac'):
            eol = '\n' if platform == 'win' else '\r\n'
            pattern = '🔹'+eol+'AA'
            def search(**k):
                return self.query(platform,'search',**k)
            found = search(needle=pattern)
            self.assertEqual((found['block'],found['offset']), (0,2))
            second = search(needle=pattern, offset=3)
            self.assertEqual(second['offset'],utf16(data[3:data.find('🔹'.encode(),11)], platform))
            first = search(needle=pattern, block=second['block'], offset=second['offset'], back=True)
            self.assertEqual(first['offset'], 2)
            last = search(needle='xyz', back=True)
            start = self.query(platform,block=last['block'])['bounds'][-1][0]
            self.assertTrue(last['wrapped'])
            self.assertEqual(last['offset'], utf16(data[start:-3],platform))
            self.assertFalse(search(needle='XYZ')['found'])
            self.assertFalse(search(needle='\ufeff')['found'])
            self.assertFalse(search(needle='xyz汉字')['found'])
            for backwards in (False,True):
                self.assertTrue(search(needle='xyz',block=last['block'],offset=last['offset']+1,back=backwards)['found'])
            marks = boundaries(data, platform)
            self.assertEqual(search(needle=pattern,edits=[[0,10]],offset=1000000)['block'],1)
            edited = self.query(platform,'line',line=11,edits=[[0,10]])
            self.assertEqual((edited['block'],edited['lineInBlock']), (1,0))
            edited = self.query(platform,block=3,edits=[[0,10]])
            self.assertEqual(edited['first'],11+breaks(data[marks[1][0]:marks[2][0]]))
            self.assertFalse(search(needle='xyz',edits=[[len(marks)-2,0]])['found'])
            self.assertFalse(self.query(platform,'line',line=96002)['found'])
            info = dict(edits=[[len(marks)-2,1]])
            terminal = self.query(platform,terminalBreak=True,**info)
            self.assertEqual(terminal['total']+1,self.query(platform,terminalBreak=False,**info)['total'])

    def test_utf8_seam(self):
        needle = 'a🔹b'
        data = b'x'*(STEP-2)+needle.encode()+b'x'*(STEP*4)
        self.path.write_bytes(data)
        for platform in ('win','mac'):
            for back in (False,True):
                for block,offset in [(0,STEP-1),(1,0),(2,120)]:
                    hit = self.query(platform,'search',needle=needle,block=block,offset=offset,back=back)
                    self.assertEqual((hit['block'],hit['offset']), (0, STEP-2))
                    self.assertFalse(self.query(platform,'search',needle=needle,block=block,offset=offset,back=back,
                                                edits=[[1,0]])['found'])

    def test_persistence(self):
        data = b'A_PRIVATE_VALUE\t1234\r\n'*100000
        self.path.write_bytes(data)
        check = self.query(op='check')
        self.assertFalse(self.cache.exists())
        cold = self.query(op='line',line=99999,id=check['id'])
        self.assertTrue(cold['stored'] and not cold['cached'])
        saved, = self.cache.iterdir()
        self.assertEqual(stat.S_IMODE(saved.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(self.cache.stat().st_mode), 0o700)
        self.assertNotIn(b'A_PRIVATE_VALUE', saved.read_bytes())
        original = saved.stat().st_mtime_ns
        self.server.close()
        self.server = self.worker()
        warm = self.query('win','line',line=99999,id=cold['id'])
        self.assertTrue(warm['cached'] and warm['stored'])
        self.assertEqual(saved.stat().st_mtime_ns, original)
        self.assertFalse(self.server.progress)
        self.assertEqual(warm['total'], 100000)
        old = self.path.stat()
        with self.path.open('r+b') as out:
            out.write(b'\n')
        os.utime(self.path,ns=(old.st_atime_ns,old.st_mtime_ns))
        self.assertEqual(self.server.request(self.path,id=cold['id'])['error'],'changed')
        update = self.query()
        self.assertTrue(update['stored'] and not update['cached'])
        self.assertEqual(update['total'],100001)
        other = self.root/'new'
        other.write_bytes(data)
        os.utime(other,ns=(old.st_atime_ns,old.st_mtime_ns))
        os.replace(other,self.path)
        self.assertEqual(self.server.request(self.path,id=update['id'])['error'],'changed')
        self.assertFalse(self.query()['cached'])
        raw = saved.read_bytes()
        for bad in [raw[:20], raw[:-1]+bytes([raw[-1]^7])]:
            saved.write_bytes(bad)
            self.assertFalse(self.query()['cached'])
            self.assertEqual(saved.read_bytes(),raw)
        self.assertEqual(list(self.cache.iterdir()),[saved])
        path = self.root/'linked'
        path.symlink_to(self.path)
        self.assertEqual(self.server.request(path)['error'],'changed')
        self.cache.chmod(0o755)
        self.assertFalse(self.query()['stored'])
        edit = self.query(edits=[[0,1]])
        self.assertTrue(edit['cached'] and not edit['stored'])
        self.assertNotEqual(edit['total'],100000)
        self.assertEqual(self.query()['total'],100000)
        self.assertFalse(self.server.progress)

    @unittest.skipUnless(os.environ.get('KITE_INDEX_BIG'), 'optional 2 GiB fixture')
    def test_big(self):
        block = b'RECORD_A\t012345\n' * 65536
        n = (2<<30)//len(block)+1
        with self.path.open('wb') as out:
            for _ in range(n):
                out.write(block)
            out.write(b'END')
        last = self.query('mac','line',line=n*65536+1)
        self.assertEqual(last['total'],n*65536+1)
        s = self.query('win','search',needle='END')
        self.assertEqual(last['block'], s['block'])
        self.assertTrue(s['cached'])
        self.assertLess(self.server.received,65536)
        print('PASS server index, jump, search across',self.path.stat().st_size,'bytes,',
              self.server.received,'response bytes,',next(self.cache.iterdir()).stat().st_size,'cache bytes')


if __name__ == '__main__':
    unittest.main()
