"""Drive the server's real save protocol in an isolated process and temporary folder.

KITE_INPLACE_BIG=1 also exercises an uncached, sparse 32 GiB TSV. No SSH needed.
"""
import base64
import fcntl
import hashlib
import json
import os
from pathlib import Path
import select
import stat
import struct
import subprocess
import sys
import tempfile
import time
import unittest

RES = Path(__file__).resolve().parent.parent / 'Resources'
SOURCE = '\n'.join((RES / name).read_text(encoding='utf8')
                   for name in ('kite_save.py', 'kite_index.py'))

# Patch only the child process and only writes to the fixture's inode. A real
# process exit leaves all on-disk state intact and bypasses Python's cleanup.
FAULT = """
import os, errno
_target = %r
_fault = %r
_real_write = os.pwrite
_real_sync = os.fsync
_writes = 0
_failed = False
def _sync(fd):
    global _failed
    st = os.fstat(fd)
    if _writes and not _failed and (st.st_dev, st.st_ino) == _target:
        _failed = True
        if _fault == 'sync_error':
            raise OSError(errno.EIO, 'test fault')
        if _fault == 'crash_at_sync':
            _real_sync(fd)
            os._exit(91)
    return _real_sync(fd)
def _write(fd, data, offset):
    global _writes
    st = os.fstat(fd)
    if (st.st_dev, st.st_ino) == _target:
        _writes += 1
        if _fault in ('crash', 'interrupt_rollback'):
            n = _real_write(fd, data[:3 if _fault == 'crash' else 1], offset)
            os.fsync(fd)
            os._exit(91)
        if _fault == 'external' and _writes == 1:
            # A noncooperating writer edits the second span first, to
            # exactly the value we planned to write there.
            _real_write(fd, b'9', st.st_size-15)
        if _fault == 'enospc':
            if _writes == 1:
                return _real_write(fd, data[:3], offset)
            if _writes == 2:
                raise OSError(errno.ENOSPC, 'test fault')
        if _fault == 'short':
            return _real_write(fd, data[:2], offset)
    return _real_write(fd, data, offset)
os.pwrite = _write
os.fsync = _sync
"""


class InPlace(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.path = self.root / "LOG 演示's.tsv"
        name = hashlib.sha256(os.fsencode(self.path.name)).hexdigest()
        self.journal = self.root / ('.kitedesk-' + name + '.undo')
        self.original = b'header\tvalue\r\n' + b'LOG123\t12345678\r\n' * 200000 + b'final'
        self.path.write_bytes(self.original)
        self.path.chmod(0o640)
        self.inode = self.path.stat().st_ino
        self.first = self.original.index(b'12345678')
        self.last = self.original.rindex(b'12345678')
        self.edits = [(self.first, self.first + 8, b'87654321'),
                      (self.last, self.last + 1, b'9')]
        self.process = None
        self.addCleanup(self.stop)

    def start(self, fault=''):
        self.stop()
        self.tx = self.version = ''
        st = self.path.stat()
        prelude = FAULT % ((st.st_dev, st.st_ino), fault) if fault else ''
        env = dict(os.environ, KITEDESK_INDEX_CACHE=str(self.root / 'idx'))
        self.process = subprocess.Popen([sys.executable, '-I', '-u', '-c', prelude + SOURCE],
                                        env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def stop(self):
        if self.process:
            p, self.process = self.process, None
            p.stdin.close()
            try:
                p.wait(timeout=5)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait()
                raise
            finally:
                p.stdout.close()

    def ask(self, op, **fields):
        if not self.process:
            self.start()
        p = self.process
        st = self.path.stat()
        args = dict(op=op, path=str(self.path), size=st.st_size, mtime=st.st_mtime_ns//10**9,
                    id=self.version, platform='mac', tx=self.tx)
        args.update(fields)
        data = json.dumps(args).encode()
        p.stdin.write(struct.pack('>I', len(data)) + data)
        p.stdin.flush()
        deadline = time.monotonic() + 8

        def read(n):
            out = bytearray()
            while len(out) < n:
                ready, _, _ = select.select([p.stdout], [], [], max(0, deadline - time.monotonic()))
                if not ready:
                    p.kill()
                    self.fail(op + ' timed out')
                chunk = os.read(p.stdout.fileno(), n - len(out))
                if not chunk:
                    raise EOFError()
                out.extend(chunk)
            return out
        while True:
            n, = struct.unpack('>I', read(4))
            self.assertLessEqual(n, 1 << 20)
            result = json.loads(read(n))
            if 'progress' not in result:
                return result

    def ok(self, op, **fields):
        result = self.ask(op, **fields)
        self.assertTrue(result['ok'], result.get('error'))
        return result

    def part(self, start, edits):
        with self.path.open('rb') as src:
            src.seek(start)
            old = src.read(131072)
        self.ok('savePart', at=start, end=start + len(old), sha=hashlib.sha256(old).hexdigest(),
                changes=[[a, b, base64.b64encode(t).decode()] for a, b, t in edits])

    def check(self, expected, inplace=True):
        st = self.path.stat()
        self.assertEqual(st.st_ino == self.inode, inplace)
        self.assertEqual(stat.S_IMODE(st.st_mode), 0o640)
        self.assertEqual(st.st_size, len(expected))
        self.assertTrue(self.path.read_bytes() == expected, 'unexpected destination bytes')

    def prepare(self, edits=None):
        edits = self.edits if edits is None else edits
        expected = self.original
        for a, b, t in reversed(edits):
            expected = expected[:a] + t + expected[b:]
        self.tx = self.ok('saveBegin', newSize=len(expected))['tx']
        for edit in edits:
            self.part(edit[0] // 131072 * 131072, [edit])
        self.check(self.original)
        self.ok('saveReady')
        self.check(self.original)
        return expected

    def clean(self):
        self.assertFalse(list(self.root.glob('.kitedesk-*')))

    def test_disjoint_ranges_and_short_writes(self):
        self.start('short')
        expected = self.prepare()
        result = self.ok('saveCommit')
        self.assertTrue(result['inplace'])
        self.assertEqual(result['uploaded'], 9)
        self.assertEqual(result['written'], 9)
        self.assertTrue(0 < result['journalBytes'] < 65536)
        self.check(expected)
        self.assertFalse(self.ask('saveCommit')['ok'])
        self.clean()

    def test_balanced_insert_delete_and_cached_index(self):
        self.version = self.ok('window', block=2)['id']
        expected = self.prepare([(110, 110, b'x\n'), (1700, 1702, b'')])
        result = self.ok('saveCommit')
        self.assertTrue(result['inplace'])
        self.assertEqual(result['mode'], 'updated')
        self.assertLess(result['scanned'], 65536)
        self.assertLess(result['journalBytes'], 65536)
        self.check(expected)
        self.clean()
        self.start()
        self.version = result['id']
        check = self.ok('line', platform='win', line=16)
        self.assertTrue(check['cached'])
        self.assertEqual(check['total'], expected.count(b'\n') + 1)

    def test_utf8_byte_length_and_trimming(self):
        # A single Chinese code point replaces three ASCII bytes. The client
        # sends a whole block, but only the differing interior should be written.
        data = self.original[:self.first] + '新'.encode() + self.original[self.first+3:131072]
        expected = self.prepare([(0, 131072, data)])
        result = self.ok('saveCommit')
        self.assertTrue(result['inplace'])
        self.assertEqual(result['written'], 3)
        self.assertLess(result['journalBytes'], 65536)
        self.check(expected)
        self.clean()

    def test_unequal_size_atomic(self):
        expected = self.prepare([(self.first, self.first + 1, b'10')])
        result = self.ok('saveCommit')
        self.assertFalse(result['inplace'])
        self.check(expected, inplace=False)
        self.clean()

    def test_abort_and_disconnect(self):
        for abort in (True, False):
            self.prepare()
            if abort:
                self.ok('saveAbort')
            else:
                self.stop()
            self.check(self.original)
            self.clean()

    def test_conflicting_write_same_mtime(self):
        self.prepare()
        mtime = self.path.stat().st_mtime_ns
        other = self.original[:-4] + b'abcd'
        self.path.write_bytes(other)
        os.utime(self.path, ns=(mtime, mtime))
        self.assertEqual(self.ask('saveCommit').get('error'), 'changed')
        self.check(other)
        self.clean()

    def test_late_conflict_keeps_external_edit(self):
        self.start('external')
        self.assertEqual(self.last, len(self.original)-15)
        self.prepare()
        self.assertEqual(self.ask('saveCommit').get('error'), 'changed')
        self.check(self.original[:self.last]+b'9'+self.original[self.last+1:])
        self.clean()

    def test_links_refused(self):
        link = self.root / 'link.tsv'
        for symlink in (True, False):
            if symlink:
                link.symlink_to(self.path)
            else:
                os.link(self.path, link)
            result = self.ask('saveBegin', path=str(link), newSize=len(self.original))
            self.assertIn(result.get('error'), ('unsafe', 'changed', 'failed'))
            self.check(self.original)
            link.unlink()
            self.clean()

    def test_file_lock(self):
        with self.path.open('r+b') as other:
            fcntl.flock(other, fcntl.LOCK_EX | fcntl.LOCK_NB)
            result = self.ask('saveBegin', newSize=len(self.original))
            self.assertEqual(result.get('error'), 'busy')
            self.check(self.original)
            self.clean()
        self.prepare()
        self.ok('saveAbort')
        self.clean()

    def test_rollback_on_write_or_sync_failure(self):
        for fault in ('enospc', 'sync_error'):
            with self.subTest(fault=fault):
                self.start(fault)
                self.prepare()
                self.assertFalse(self.ask('saveCommit')['ok'])
                self.check(self.original)
                self.clean()

    def expect_crash(self, op):
        with self.assertRaises(EOFError):
            self.ask(op)
        self.assertEqual(self.process.wait(timeout=5), 91)
        self.stop()
        self.assertEqual(stat.S_IMODE(self.journal.stat().st_mode), 0o600)
        self.assertLess(self.journal.stat().st_size, 65536)

    def interrupted_save(self):
        self.start('crash')
        self.prepare()
        self.expect_crash('saveCommit')
        a = self.first
        self.check(self.original[:a] + b'876' + self.original[a+3:])

    def test_recover_after_two_interruptions(self):
        self.interrupted_save()
        self.start('interrupt_rollback')
        self.expect_crash('saveRecover')
        self.assertTrue(self.ok('saveRecover')['recovered'])
        self.check(self.original)
        self.assertFalse(self.ok('saveRecover')['recovered'])
        self.clean()

    def test_crash_after_data_sync_before_commit(self):
        self.start('crash_at_sync')
        expected = self.prepare()
        self.expect_crash('saveCommit')
        self.check(expected)
        self.assertTrue(self.ok('saveRecover')['recovered'])
        self.check(self.original)
        self.clean()

    def refused_recovery(self):
        before, undo = self.path.read_bytes(), self.journal.read_bytes()
        result = self.ask('saveRecover')
        self.assertIn(result.get('error'), ('recovery', 'unsafe', 'changed', 'uncertain'))
        self.assertTrue(self.path.read_bytes() == before)
        self.assertEqual(self.journal.read_bytes(), undo)

    def test_recovery_conflicting_bytes(self):
        self.interrupted_save()
        with self.path.open('r+b') as other:
            other.seek(self.last)
            other.write(b'!')
        self.refused_recovery()

    def test_recovery_corrupt_undo(self):
        self.interrupted_save()
        raw = bytearray(self.journal.read_bytes())
        raw[-1] ^= 1  # Valid records, bad checksum at EOF. Must preflight the whole journal.
        self.journal.write_bytes(raw)
        self.refused_recovery()

    def test_unresolved_journal_blocks_new_transactions(self):
        self.interrupted_save()
        partial, undo = self.path.read_bytes(), self.journal.read_bytes()
        for delta in (0, 1):
            result = self.ask('saveBegin', newSize=len(self.original) + delta)
            self.assertEqual(result.get('error'), 'recovery')
            self.check(partial)
            self.assertEqual(self.journal.read_bytes(), undo)
        self.assertTrue(self.ok('saveRecover')['recovered'])
        self.check(self.original)
        self.clean()

    def test_recovery_replaced_inode(self):
        self.interrupted_save()
        replacement = self.root / 'replacement.tsv'
        replacement.write_bytes(self.path.read_bytes())
        os.replace(replacement, self.path)
        self.refused_recovery()

    @unittest.skipUnless(os.environ.get('KITE_INPLACE_BIG') == '1', 'enable KITE_INPLACE_BIG=1')
    def test_sparse_32_gib_tail_edit(self):
        head = b'header\tvalue\n'
        tail = b'\nlast\t12345678\n'
        end = (32 << 30) + 777
        with self.path.open('wb') as f:
            f.write(head)
            f.seek(end - len(tail))
            f.write(tail)
        old = self.path.stat()
        self.assertLess(old.st_blocks * 512, 1 << 20)
        # Never request a window or a line here. There must be no index.
        a = end - 2
        begin = self.ok('saveBegin', newSize=end)
        self.assertTrue(begin['inplace'])
        self.tx = begin['tx']
        self.part(end - 131072, [(a, a + 1, b'9')])
        ready = self.ok('saveReady')
        self.assertLess(ready['journalBytes'], 65536)
        for sibling in self.root.iterdir():
            if sibling != self.path and sibling.is_file():
                self.assertLess(sibling.stat().st_size, 65536)
        with self.path.open('rb') as f:
            f.seek(a)
            self.assertEqual(f.read(1), b'8')
        result = self.ok('saveCommit')
        self.assertTrue(result['inplace'])
        self.assertEqual((result['uploaded'], result['written']), (1, 1))
        self.assertTrue(0 < result['journalBytes'] < 65536)
        self.assertEqual(result['mode'], 'missing')
        self.assertEqual(result['scanned'], 0)
        self.assertFalse(list((self.root / 'idx').glob('*.idx')))
        new = self.path.stat()
        self.assertEqual((new.st_ino, new.st_size), (old.st_ino, end))
        self.assertLess(new.st_blocks * 512, 1 << 20)
        with self.path.open('rb') as f:
            self.assertEqual(f.read(len(head)), head)
            f.seek(end // 2)
            self.assertEqual(f.read(1024), bytes(1024))
            f.seek(end - len(tail))
            self.assertEqual(f.read(), tail[:-2] + b'9\n')
        self.clean()
        print('32 GiB sparse TSV: allocated %d -> %d bytes, wrote %d, undo %d bytes'
              % (old.st_blocks * 512, new.st_blocks * 512, result['written'], result['journalBytes']))


if __name__ == '__main__':
    unittest.main()
