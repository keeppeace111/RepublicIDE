"""RepublicIDE node-side index and literal search, using Python 3 stdlib only.

The SSH command is constant. Paths and search terms travel on the private
stream. Only sparse byte coordinates and newline counts enter the cache.
"""
import array
from bisect import bisect_left, bisect_right
import hashlib
import json
import os
import stat
import struct
import sys
import tempfile
import time

STEP = 128 * 1024
LOOK = STEP // 2
LIMIT = 1024 * 1024
MAGIC = b'KITEIX01'
SPARSE = b'KITEIX02'
NOFOLLOW = getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_NONBLOCK', 0)


class Changed(Exception):
    pass


def send(obj):
    data = json.dumps(obj, separators=(',', ':')).encode('ascii')
    packet = memoryview(struct.pack('>I', len(data)) + data)
    while packet:
        packet = packet[os.write(1, packet):]


class Progress:
    def __init__(self, size):
        self.size = size
        self.last = 0

    def report(self, done):
        now = time.monotonic()
        if now - self.last >= 0.20:
            send({'progress': min(done, self.size), 'size': self.size})
            self.last = now


def regular(path):
    if not stat.S_ISREG(os.lstat(path).st_mode):
        raise Changed()
    return os.fdopen(os.open(path, os.O_RDONLY | NOFOLLOW), 'rb')


def fingerprint(st):
    if not stat.S_ISREG(st.st_mode):
        raise Changed()
    return st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns


def cache_path(name):
    folder = os.environ.get('KITEDESK_INDEX_CACHE') or os.path.expanduser('~/.cache/kitedesk/line-index-v1')
    if not os.path.isabs(folder):
        return None
    try:
        os.makedirs(folder, 0o700, exist_ok=True)
        st = os.lstat(folder)
        if stat.S_ISDIR(st.st_mode) and st.st_uid == os.geteuid() and not st.st_mode & 0o077:
            return os.path.join(folder, name + '.idx')
    except OSError:
        pass
    return None


class Marks:
    """Immutable, byte-addressed newline checkpoints, independent of the
    display block grid. A length-changing patch shifts subsequent offsets,
    but does not cause any text past the modified span to be recounted."""
    def __init__(self):
        self.positions = array.array('Q')
        self.lines = array.array('Q')

    def add(self, pos, lines):
        # Compact only by dropping redundant marks. Gaps never exceed two
        # steps, and any two adjacent gaps together span more than one step.
        xs, ys = self.positions, self.lines
        if xs and pos == xs[-1]:
            if ys[-1] != lines:
                raise Changed()
            return
        if xs and (pos < xs[-1] or lines < ys[-1] or pos-xs[-1] > 2*STEP):
            raise Changed()
        if len(xs) >= 2 and pos - xs[-2] <= STEP:
            xs.pop()
            ys.pop()
        xs.append(pos)
        ys.append(lines)

    def encode(self):
        data = array.array('Q', [0]) * (2*len(self.positions))
        data[::2] = self.positions
        data[1::2] = self.lines
        return data

    @classmethod
    def decode(cls, data, size):
        m = cls()
        m.positions, m.lines = data[::2], data[1::2]
        xs, ys = m.positions, m.lines
        if xs[0] or ys[0] or xs[-1] != size:
            return None
        for i in range(1, len(xs)):
            gap = xs[i] - xs[i-1]
            if not 0 < gap <= 2*STEP or not 0 <= ys[i]-ys[i-1] <= gap:
                return None
        return m

    def memory(self):
        return 16*len(self.positions)


def pages_for(size):
    return max(1, size//STEP + (size % STEP > LOOK+4))


def cache_key(path):
    return hashlib.sha256(os.fsencode(path)).hexdigest()


def cache_identity(key, st):
    return hashlib.sha256((key+repr(st)).encode('ascii')).digest()


def restore(dest, identity, size):
    if not dest:
        return None
    try:
        with regular(dest) as f:
            st = os.fstat(f.fileno())
            if st.st_uid != os.geteuid() or st.st_mode & 0o077:
                return None
            magic = f.read(8)
            if f.read(32) != identity:
                return None
            # Never trust a size from cache metadata for an allocation.
            pages = pages_for(size)
            count = (st.st_size-72)//8
            if magic == MAGIC:
                if count != 6*(pages+1):
                    return None
            elif magic == SPARSE:
                if count%2 or not 2 <= count <= 4*(pages+2):
                    return None
            else:
                return None
            if st.st_size != 72+8*count:
                return None
            table = array.array('Q')
            table.fromfile(f, count)
            if hashlib.sha256(table).digest() == f.read(32):
                if sys.byteorder != 'little':
                    table.byteswap()
                if magic == SPARSE:
                    return Marks.decode(table, size)
                return table
    except (OSError, EOFError, Changed):
        pass
    return None


def persist(dest, identity, table):
    if not dest:
        return False
    name = None
    try:
        fd, name = tempfile.mkstemp(prefix='.building-', dir=os.path.dirname(dest))
        with os.fdopen(fd, 'wb') as out:
            sparse = isinstance(table, Marks)
            out.write((SPARSE if sparse else MAGIC) + identity)
            if sparse:
                table = table.encode()
            if sys.byteorder != 'little':
                table.byteswap()
            try:
                table.tofile(out)
                out.write(hashlib.sha256(table).digest())
            finally:
                if sys.byteorder != 'little':
                    table.byteswap()
        os.replace(name, dest)
        return True
    except OSError:
        return False
    finally:
        if name:
            try:
                os.unlink(name)
            except OSError:
                pass


def cut(data, center, mac):
    # Match PagedFile.piece and PagedFile.boundary byte for byte, including
    # their different CRLF lookahead and backward limits on long records.
    if data[center-1] == 10 or (data[center-1] == 13 and data[center] != 10):
        return center, 0
    limit = center + LOOK
    n = data.find(b'\n', center, limit)
    cr = data.find(b'\r', center, limit if n < 0 else n)
    if cr >= 0:
        end = cr + 1 + (data[cr+1] == 10)
        if mac or end <= limit:
            return end, 0
    elif n >= 0:
        return n + 1, 0
    lower = center - (49152 if mac else 32768) - 1
    prior = max(data.rfind(b'\r', lower, center-1), data.rfind(b'\n', lower, center-1))
    if prior >= 0:
        return prior + 1, 0
    end = center
    while end < center + 3 and data[end] & 192 == 128:
        end += 1
    return end, 1


def breaks(data, left, right):
    n = data.count(b'\n', left, right)
    if data.find(b'\r', left, right) >= 0:
        n += data.count(b'\r', left, right) - data.count(b'\r\n', left, right)
    return n


def build(f, size, pages, progress):
    # Each mark has Mac and Windows triples (byte offset, breaks before,
    # split line). One sequential pass with bounded overlap builds both.
    f.seek(0)
    data = f.read(min(size, STEP+LOOK+2))
    bom = 3 if data.startswith(b'\xef\xbb\xbf') else 0
    table = array.array('Q', (bom, 0, 0, 0, 0, 0))
    base = 0
    for i in range(1, pages+1):
        target = min(size, i*STEP+LOOK+2) if i < pages else size
        if target > f.tell():
            data += f.read(target-f.tell())
        if f.tell() != target:
            raise Changed()
        if i < pages:
            mac, ms = cut(data, i*STEP-base, True)
            win, ws = cut(data, i*STEP-base, False)
        else:
            mac = win = len(data)
            ms = ws = 0
        m = table[-5] + breaks(data, table[-6]-base, mac)
        if mac == win:
            w = m
        else:
            w = table[-2] + breaks(data, table[-3]-base, win)
        table.extend((base+mac, m, ms, base+win, w, ws))
        trim = min(mac, win)
        base += trim
        data = data[trim:]
        progress.report(target)
    return table


def interval_breaks(read, start, end):
    # P(x) counts CR and unpaired LF in [0,x). A sparse checkpoint can fall
    # inside a CRLF pair, so inspect the byte just before the interval.
    if start == end:
        return 0
    left = int(start > 0)
    raw = read(start-left, end)
    return breaks(raw, left, len(raw)) - int(left and raw[:2] == b'\r\n')


def revise(before, after, old, size, target, changes):
    if isinstance(old, Marks):
        xs, ys = old.positions, old.lines
    else:
        # 0.14 used six integers per snapped editor boundary. Either
        # platform's checkpoints suffice. Start at zero even with a BOM.
        xs, ys = old[::6], old[1::6]
        xs[0] = 0
        if size == 0:
            xs.pop()
            ys.pop()
    if xs[-1] != size:
        raise Changed()
    edits = []
    for start, end, length in changes:
        if not 0 <= start <= end <= size or length < 0:
            raise Changed()
        if edits and start < edits[-1][1]:
            raise Changed()
        if edits and edits[-1][1] == start:
            prev = edits.pop()
            start, length = prev[0], prev[2]+length
        edits.append((start, end, length))
    if size + sum(n-(b-a) for a,b,n in edits) != target:
        raise Changed()

    def read(f, a, b):
        nonlocal scanned
        f.seek(a)
        data = f.read(b-a)
        if len(data) != b-a:
            raise Changed()
        scanned += len(data)
        return data

    def original(a,b):
        return read(before,a,b)

    def saved(a,b):
        return read(after,a,b)

    result = Marks()
    scanned = byte_shift = line_shift = cursor = e = 0
    while e < len(edits):
        # A patch can affect the LF immediately after its end, but never
        # any later byte. Group patches sharing the same enclosing interval.
        first = e
        lo = bisect_right(xs, edits[e][0])-1
        hi = min(len(xs)-1, bisect_right(xs, edits[e][1]))
        shift = byte_shift
        while True:
            a,b,n = edits[e]
            shift += n-(b-a)
            e += 1
            if e == len(edits) or edits[e][0] >= xs[hi]:
                break
            hi = min(len(xs)-1, bisect_right(xs, edits[e][1]))
        while cursor <= lo:
            result.add(xs[cursor]+byte_shift, ys[cursor]+line_shift)
            cursor += 1
        start, end = xs[lo]+byte_shift, xs[hi]+shift
        # For sparse small edits, inspect just the changed bytes and one
        # neighbour on either side. Large deletions instead recount only
        # the surviving fragments, without scanning the deleted text.
        if (e-first <= 32 and end-start <= 2*STEP and
                sum(b-a+n+4 for a,b,n in edits[first:e]) < end-start):
            lines = ys[hi]+line_shift
            delta = byte_shift
            for a,b,n in edits[first:e]:
                lines += interval_breaks(saved,a+delta,min(target,a+delta+n+1))
                lines -= interval_breaks(original,a,min(size,b+1))
                delta += n-(b-a)
            result.add(end, lines)
        else:
            lines = ys[lo]+line_shift
            while start < end:
                stop = min(end, start+STEP)
                lines += interval_breaks(saved,start,stop)
                result.add(stop, lines)
                start = stop
        cursor = hi+1
        line_shift = lines-ys[hi]
        byte_shift = shift
    while cursor < len(xs):
        result.add(xs[cursor]+byte_shift, ys[cursor]+line_shift)
        cursor += 1
    if not result.positions or result.positions[-1] != target:
        raise Changed()
    return result, scanned


def incremental(before, after, path, changes, original=None):
    """Called after atomic replacement. Never rebuild an absent index here.
    original captures the prior inode's ctime *before* it lost a link."""
    global volatile
    absent = dict(mode='missing', scanned=0)
    if original is None:
        original = fingerprint(os.fstat(before.fileno()))
    key = cache_key(path)
    cache = cache_path(key)
    identity = cache_identity(key, original)
    old = restore(cache, identity, original[2])
    if old is None and volatile is not None and volatile[0] == identity:
        old = volatile[1]
    if old is None:
        return absent
    try:
        if fingerprint(os.fstat(before.fileno()))[:4] != original[:4]:
            return absent
        current = fingerprint(os.fstat(after.fileno()))
        marks, scanned = revise(before, after, old, original[2], current[2], changes)
        if (fingerprint(os.fstat(after.fileno())) != current or
                fingerprint(os.lstat(path)) != current):
            return absent
        identity = cache_identity(key, current)
        if persist(cache, identity, marks):
            return dict(mode='updated', scanned=scanned)
        if marks.memory() <= 32*1024*1024:
            volatile = identity, marks
            return dict(mode='temporary', scanned=scanned)
    except (Changed, OSError, OverflowError, ValueError, IndexError):
        pass
    return absent


def prepare_equal_index(before, projected, path, changes, original):
    # Read OLD counts before any write. The projected reader overlays just the
    # modified spans onto the current data, including CRLF seam neighbours.
    key = cache_key(path)
    dest = cache_path(key)
    identity = cache_identity(key, original)
    size = original[2]
    old = restore(dest,identity,size)
    if old is None and volatile is not None and volatile[0] == identity:
        old = volatile[1]
    if old is None:
        return None
    marks, scanned = revise(before,projected,old,size,size,changes)
    return (dest,key,marks,scanned)


def finish_equal_index(plan,path,info):
    global volatile
    dest,key,marks,scanned = plan
    identity = cache_identity(key, info)
    if fingerprint(os.lstat(path)) == info:
        if persist(dest,identity,marks):
            return dict(mode='updated',scanned=scanned)
        if marks.memory() <= 32*1024*1024:
            volatile = identity,marks
            return dict(mode='temporary',scanned=scanned)
    return dict(mode='missing',scanned=scanned)


class Boundaries:
    """Reconstruct only client boundaries required for this request.
    A four-chunk cache also keeps forward/backward searches sequential."""
    def __init__(self, f, marks, win):
        self.f, self.marks, self.win = f, marks, win
        self.size = marks.positions[-1]
        self.pages = pages_for(self.size)
        self.chunks = {}
        self.centers = {}

    def read(self, a, b):
        parts = []
        while a < b:
            base = a//STEP*STEP
            if base not in self.chunks:
                self.f.seek(base)
                n = min(STEP, self.size-base)
                data = self.f.read(n)
                if len(data) != n:
                    raise Changed()
                if len(self.chunks) >= 4:
                    del self.chunks[max(self.chunks, key=lambda x: abs(x-base))]
                self.chunks[base] = data
            end = min(base+STEP,b)
            parts.append(self.chunks[base][a-base:end-base])
            a = end
        return b''.join(parts)

    def point(self, i):
        if i == self.pages:
            return self.size, False
        if not i:
            return (3 if not self.win and self.read(0,min(self.size,3))==b'\xef\xbb\xbf' else 0),False
        if i not in self.centers:
            x = i*STEP
            begin = x-49152-1
            block = self.read(begin,x+LOOK+2)
            pos, split = cut(block,x-begin,not self.win)
            if len(self.centers) >= 64:
                self.centers.clear()
            self.centers[i] = (begin+pos, bool(split))
        return self.centers[i]

    def prefix(self, i):
        offset = self.point(i)[0]
        xs = self.marks.positions
        k = bisect_right(xs,offset)-1
        return self.marks.lines[k]+interval_breaks(self.read,xs[k],offset)

    def narrow(self, target):
        # Existing counts bracket the target break. Only nearby nominal
        # editor blocks need to be snapped, even for a jump to the last row.
        xs = self.marks.positions
        k = bisect_left(self.marks.lines,target)
        return max(0,xs[max(0,k-1)]//STEP-1), min(self.pages,xs[k]//STEP+2)


def units(raw):
    return len(raw.decode('utf-8').encode('utf-16-le')) // 2


class Document:
    def __init__(self, f, req, table, progress):
        self.f = f
        self.progress = progress
        self.win = req['platform'] == 'win'
        self.base = 3 if self.win else 0
        self.table = table
        self.dynamic = Boundaries(f,table,self.win) if isinstance(table,Marks) else None
        self.pages = self.dynamic.pages if self.dynamic else len(table)//6 - 1
        self.keys = []
        self.adjust = [0]
        self.edits = {}
        for i, n in req.get('edits', []):
            if not 0 <= i < self.pages or not 0 <= n <= 2**48:
                raise ValueError()
            self.edits[i] = n - (self.prefix(i+1)-self.prefix(i))
        self.keys = sorted(self.edits)
        for i in self.keys:
            self.adjust.append(self.adjust[-1]+self.edits[i])
        end = self.start(self.pages)
        if end:
            f.seek(end-1)
        terminal = bool(req.get('terminalBreak', False)) if self.pages-1 in self.edits else f.read(1) in (b'\r', b'\n')
        self.total = max(1, self.prefix(self.pages) + int(not terminal))

    def start(self, i):
        if self.dynamic:
            return self.dynamic.point(i)[0]
        return self.table[i*6+self.base]

    def prefix(self, i):
        raw = self.dynamic.prefix(i) if self.dynamic else self.table[i*6+self.base+1]
        return raw + self.adjust[bisect_left(self.keys,i)]

    def split(self, i):
        if self.dynamic:
            return self.dynamic.point(i)[1]
        return bool(self.table[i*6+self.base+2])

    def window(self, i):
        if not 0 <= i < self.pages:
            raise ValueError()
        first = max(0, i-1)
        bounds = [[self.start(j), self.start(j+1), self.split(j), self.split(j+1)]
                  for j in range(first, min(self.pages, i+2))]
        return dict(found=True, block=i, first=self.prefix(first)+1, bounds=bounds)

    def line(self, number):
        if not 1 <= number <= self.total:
            return dict(found=False)
        lo, hi = 0, self.pages
        if self.dynamic and not self.edits:
            lo, hi = self.dynamic.narrow(number-1)
        while lo < hi:
            mid = (lo+hi)//2
            if self.prefix(mid) < number-1:
                lo = mid+1
            else:
                hi = mid
        i = lo
        if i == self.pages or self.prefix(i) > number-1 or self.split(i):
            i = max(0, i-1)
        return dict(self.window(i), lineInBlock=number-1-self.prefix(i))

    def block(self, i):
        lo, hi = self.start(i), self.start(i+1)
        size = hi-lo
        if not 0 <= size <= 3*STEP:
            raise ValueError()
        if self.dynamic:
            raw = self.dynamic.read(lo,hi)
        else:
            self.f.seek(lo)
            raw = self.f.read(size)
        if len(raw) != size:
            raise Changed()
        if self.win:
            if i == 0 and raw.startswith(b'\xef\xbb\xbf'):
                raw = raw[3:]
            raw = raw.replace(b'\r\n', b'\n').replace(b'\r', b'\n')
        return raw

    def search(self, req):
        needle = req['needle'].encode('utf-8')
        back, center, offset = req.get('back', False), req['block'], req['offset']
        if not needle or len(needle) > 131072 or not 0 <= center < self.pages or offset < 0:
            raise ValueError()
        direction = -1 if back else 1
        beginning = self.pages-1 if back else 0
        stop = -1 if back else self.pages
        done = 0
        for wrapped in (False, True):
            carry, prior = b'', []
            if wrapped and not back and center == 0 and offset == 0:
                break
            past = 0
            for i in range(beginning if wrapped else center, stop, direction):
                self.progress.report(done)
                done += self.start(i+1) - self.start(i)
                if i in self.edits:
                    # A local edit is a barrier, never search through stale text.
                    carry, prior = b'', []
                    if wrapped and i == center:
                        break
                    continue
                body = self.block(i)
                left = 0
                if not wrapped and i == center:
                    u16 = body.decode('utf-8').encode('utf-16-le')
                    units_at = min(len(u16), offset*2)
                    if 0 < units_at < len(u16) and 0xD8 <= u16[units_at-1] <= 0xDB:
                        units_at += -2 if back else 2
                    at = len(u16[:units_at].decode('utf-16-le').encode('utf-8'))
                    if back:
                        body = body[:at]
                    else:
                        left = at
                        body = body[at:]
                region = body + carry if back else carry + body
                pos = region.rfind(needle) if back else region.find(needle)
                if pos >= 0:
                    if not back:
                        pos -= len(carry)
                        while pos < 0:
                            i, n = prior.pop()
                            pos += n
                        left = 0 if i != center or wrapped else left
                    raw = self.block(i)
                    return dict(self.window(i), wrapped=wrapped, offset=units(raw[:left+pos]))
                keep = len(needle)-1
                carry = region[:keep] if back else (region[-keep:] if keep else b'')
                if not back:
                    if len(body) >= keep:
                        prior.clear()
                    prior.append((i, left+len(body)))
                if wrapped and (i-center)*direction > 0:
                    past += len(body)
                    if past >= keep:
                        break
        return dict(found=False)


# On a read-only home or an exhausted quota retain one bounded, immutable
# session index. Discard it on disconnect. Never retain edited counters here.
volatile = None


def handle(req):
    global volatile
    if req.get('op','').startswith('save'):
        return save_request(req)
    path = req['path']
    if not os.path.isabs(path) or req.get('platform') not in ('mac', 'win'):
        raise ValueError()
    if '_kd_journal' in globals() and _kd_exists(_kd_journal(path)):
        return dict(ok=False,error='recovery')
    with regular(path) as f:
        original = fingerprint(os.fstat(f.fileno()))
        size = original[2]
        key = cache_key(path)
        identity = cache_identity(key, original)
        token = identity.hex()

        def verify():
            if fingerprint(os.fstat(f.fileno())) != original or fingerprint(os.lstat(path)) != original:
                raise Changed()

        if req['size'] != size or int(req['mtime']) != original[3]//1000000000 or req.get('id') not in ('', None, token):
            raise Changed()
        verify()
        if req['op'] == 'check':
            return dict(ok=True, id=token)
        pages = pages_for(size)
        cache = cache_path(key)
        progress = Progress(size)
        table = restore(cache, identity, size)
        cached = stored = table is not None
        if not cached and volatile is not None and volatile[0] == identity:
            table = volatile[1]
            cached = True
        if not cached:
            table = build(f, size, pages, progress)
            verify()
            stored = persist(cache, identity, table)
            if not stored and len(table)*table.itemsize <= 32*1024*1024:
                volatile = identity, table
        doc = Document(f, req, table, progress)
        if req['op'] == 'window':
            result = doc.window(req['block'])
        elif req['op'] == 'line':
            result = doc.line(req['line'])
        elif req['op'] == 'search':
            result = doc.search(req)
        else:
            raise ValueError()
        verify()
        return dict(result, ok=True, id=token, cached=cached, stored=stored, total=doc.total)


def read_exact(n):
    parts = bytearray()
    while len(parts) < n:
        chunk = os.read(0, n-len(parts))
        if not chunk:
            raise EOFError()
        parts.extend(chunk)
    return parts


def serve():
    while True:
        length = struct.unpack('>I', read_exact(4))[0]
        if not 0 < length <= LIMIT:
            return
        try:
            result = handle(json.loads(read_exact(length).decode('utf-8')))
        except (Changed, FileNotFoundError, NotADirectoryError):
            result = dict(ok=False, error='changed')
        except BrokenPipeError:
            raise
        except OSError:
            result = dict(ok=False, error='unavailable')
        except (KeyError, ValueError, TypeError, IndexError, OverflowError, RecursionError):
            result = dict(ok=False, error='invalid')
        send(result)


if __name__ == '__main__':
    try:
        serve()
    except (EOFError, BrokenPipeError):
        pass
