"""RepublicIDE differential save. Loaded in the same process as kite_index.py.

No destination names, queries or user bytes are shell arguments. Equal-size
edits use journaled positional writes. Length changes use atomic replacement.
"""
import atexit
import base64
import hmac
import signal
import struct
import sys

_kd_pending = None


def _kd_identity(path, info):
    key = hashlib.sha256(os.fsencode(path)).hexdigest()
    return hashlib.sha256((key + repr(info)).encode('ascii')).hexdigest()


def _kd_bytes(f, pos, length):
    f.seek(pos)
    buf = f.read(length)
    if len(buf) != length:
        raise Changed()
    return buf


def _kd_write(f, data):
    view = memoryview(data)
    while view:
        n = f.write(view)
        if not n:
            raise OSError('short write')
        view = view[n:]


class _KiteMerge:
    def __init__(self):
        self.old = self.out = self.temp = None
        self.token = os.urandom(16).hex()
        self.changes = []
        self.block = None
        self.cursor = self.uploaded = 0
        self.ready = False
        self.kernel_copy = hasattr(os, 'copy_file_range')

    def begin(self, req):
        self.path = path = req['path']
        self.total = int(req['newSize'])
        if not os.path.isabs(path) or not 0 <= self.total < (1 << 63):
            raise ValueError()
        self.old = _kd_target(path)
        if _kd_exists(_kd_journal(path)):
            raise _KDSafety('recovery')
        st = os.fstat(self.old.fileno())
        self.original = fingerprint(st)
        self.size = st.st_size
        self.mode = st.st_mode & 0o777
        if (req['size'] != self.size or int(req['mtime']) != st.st_mtime_ns // 1000000000 or
                req.get('id') not in ('', None, _kd_identity(path, self.original))):
            raise Changed()
        self.verify()
        if not os.access(path, os.W_OK):
            raise PermissionError()
        fd, self.temp = tempfile.mkstemp(dir=os.path.dirname(path), prefix='.kitedesk-', suffix='.part')
        self.out = os.fdopen(fd, 'w+b', buffering=0)
        self.progress = Progress(max(1, self.total))
        return dict(ok=True, tx=self.token)

    def verify(self):
        if (fingerprint(os.fstat(self.old.fileno())) != self.original or
                fingerprint(os.lstat(self.path)) != self.original):
            raise Changed()

    def verify_temp(self):
        a = os.fstat(self.out.fileno())
        b = os.lstat(self.temp)
        if (a.st_dev, a.st_ino) != (b.st_dev, b.st_ino) or not stat.S_ISREG(b.st_mode) or a.st_nlink != 1:
            raise Changed()

    def copy_until(self, end):
        if not self.cursor <= end <= self.size or self.out.tell() + end - self.cursor > self.total:
            raise ValueError()
        while self.cursor < end:
            n = min(end-self.cursor, 4 << 20)
            copied = 0
            if self.kernel_copy:
                try:
                    copied = os.copy_file_range(self.old.fileno(), self.out.fileno(), n, self.cursor)
                except (OSError, TypeError):
                    self.kernel_copy = False
            if not copied:
                self.kernel_copy = False
                copied = min(n, 1 << 20)
                _kd_write(self.out, _kd_bytes(self.old, self.cursor, copied))
            self.cursor += copied
            self.progress.report(self.out.tell())

    def emit(self, data):
        if self.out.tell() + len(data) > self.total:
            raise ValueError()
        _kd_write(self.out, data)

    def part(self, req):
        if self.ready:
            raise ValueError()
        at, end, sha = req['at'], req['end'], req['sha']
        items = req['changes']
        if not (0 <= at <= end <= self.size and end-at <= 524288 and 0 < len(items) <= 10000):
            raise ValueError()
        if self.block != (at, end, sha):
            if self.block and at < self.block[1]:
                raise ValueError()
            self.verify()
            actual = hashlib.sha256(_kd_bytes(self.old, at, end-at)).hexdigest()
            if not hmac.compare_digest(actual, sha):
                raise Changed()
            self.block = (at, end, sha)
        for a,b,encoded in items:
            if not (at <= a <= b <= end and a >= self.cursor):
                raise ValueError()
            data = base64.b64decode(encoded, validate=True)
            self.copy_until(a)
            self.emit(data)
            self.uploaded += len(data)
            self.cursor = b
            # Coalesce only for the newline counter. The wire payload never
            # has to include the unchanged gap between adjacent edits.
            if self.changes and a - self.changes[-1][1] <= 64:
                x,y,n = self.changes[-1]
                self.changes[-1] = (x,b,n+(a-y)+len(data))
            else:
                self.changes.append((a,b,len(data)))
        return dict(ok=True)

    def prepare(self):
        if self.ready:
            raise ValueError()
        self.verify()
        self.copy_until(self.size)
        self.verify_temp()
        if self.out.tell() != self.total or os.fstat(self.out.fileno()).st_size != self.total:
            raise ValueError()
        self.out.flush()
        os.fsync(self.out.fileno())
        self.verify()
        self.sealed = fingerprint(os.fstat(self.out.fileno()))
        self.ready = True
        return dict(ok=True, uploaded=self.uploaded)

    def publish(self):
        if not self.ready:
            raise ValueError()
        self.verify_temp()
        if fingerprint(os.fstat(self.out.fileno())) != self.sealed:
            raise Changed()
        os.fchmod(self.out.fileno(), self.mode)
        os.fsync(self.out.fileno())
        self.verify()
        os.replace(self.temp, self.path)
        self.temp = None
        # After atomic rename the save succeeded. A cache failure must not
        # cause an attempted replay of already committed edits.
        info = fingerprint(os.fstat(self.out.fileno()))
        result = dict(ok=True, size=info[2], mtime=info[3]//1000000000,
                      id=_kd_identity(self.path,info), mode='missing', scanned=0,
                      uploaded=self.uploaded, cloned=False, inplace=False, written=self.total, journalBytes=0)
        try:
            if fingerprint(os.lstat(self.path)) == info:
                update = incremental(self.old, self.out, self.path, self.changes, original=self.original)
                result.update(mode=update['mode'], scanned=update['scanned'])
        except Exception:
            pass
        return result

    def close(self):
        if self.temp and self.out:
            try:
                self.verify_temp()
                os.unlink(self.temp)
            except (Changed, OSError):
                pass
        for file in (self.out, self.old):
            if file:
                try:
                    file.close()
                except OSError:
                    pass


# Equal-size writes use a private undo journal in the same directory. There is
# no file-sized clone, truncate or rename. Both helpers run on the file node.
import errno
import fcntl

_KD_MAGIC = b'KDESKU01'
_KD_FIELD = struct.Struct('>QI')
_KD_HEADER = struct.Struct('>8s32sQQQ')
_KD_RECORD = 256 * 1024


class _KDSafety(Exception):
    pass


def _kd_journal(path):
    name = hashlib.sha256(os.path.basename(path).encode('utf-8')).hexdigest()
    return os.path.join(os.path.dirname(path), '.kitedesk-' + name + '.undo')


def _kd_exists(name):
    try:
        os.lstat(name)
        return True
    except FileNotFoundError:
        return False


def _kd_lock(f):
    """Non-blocking advisory locks. Refuse writes on unprotected filesystems."""
    # flock and lockf can conflict with each other on Darwin and on NFS.
    # Use the same lock for replace, in-place writes and crash recovery.
    try:
        fcntl.flock(f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError as e:
        if e.errno in (errno.EAGAIN, errno.EACCES, errno.EWOULDBLOCK):
            raise _KDSafety('busy')
        raise _KDSafety('unsafe')


def _kd_target(path):
    obj = os.lstat(path)
    if not stat.S_ISREG(obj.st_mode):
        raise Changed()
    if obj.st_nlink != 1 or obj.st_mode & 0o6000:
        raise _KDSafety('unsafe')
    f = os.fdopen(os.open(path, os.O_RDWR | NOFOLLOW), 'r+b', buffering=0)
    try:
        _kd_lock(f)
        _kd_same(f, path, fingerprint(obj))
        return f
    except BaseException:
        f.close()
        raise


def _kd_same(f, path, expected):
    a = os.fstat(f.fileno())
    b = os.lstat(path)
    if (a.st_nlink != 1 or fingerprint(a)[:3] != expected[:3] or
            fingerprint(b)[:3] != expected[:3]):
        raise Changed()


def _kd_sync_dir(path):
    fd = os.open(os.path.dirname(path), os.O_RDONLY | getattr(os,'O_DIRECTORY',0))
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def _kd_put(fd, pos, data):
    view = memoryview(data)
    while view:
        n = os.pwrite(fd, view, pos)
        if n <= 0:
            raise OSError('short positional write')
        view = view[n:]
        pos += n


def _kd_header(path, expected):
    key = hashlib.sha256(os.path.basename(path).encode('utf-8')).digest()
    return _KD_HEADER.pack(_KD_MAGIC,key,*expected[:3])


def _kd_records(log, path, expected):
    """Check record bounds and digest on every pass, including recovery."""
    size = os.fstat(log.fileno()).st_size
    limit = size - 32
    head = _kd_header(path, expected)
    if limit < len(head) or _kd_bytes(log,0,len(head)) != head:
        raise _KDSafety('recovery')
    h = hashlib.sha256(head)
    pos, last = len(head), 0
    while pos < limit:
        field = _kd_bytes(log,pos,_KD_FIELD.size)
        at, n = _KD_FIELD.unpack(field)
        pos += len(field)
        if at < last or not 0 < n <= _KD_RECORD or at+n > expected[2] or pos+2*n > limit:
            raise _KDSafety('recovery')
        old = _kd_bytes(log,pos,n)
        new = _kd_bytes(log,pos+n,n)
        h.update(field); h.update(old); h.update(new)
        pos += 2*n
        last = at+n
        yield at,old,new
    if pos != limit or not hmac.compare_digest(h.digest(),_kd_bytes(log,pos,32)):
        raise _KDSafety('recovery')


def _kd_log_id(log,name):
    a = os.fstat(log.fileno())
    if (a.st_nlink != 1 or not stat.S_ISREG(a.st_mode) or a.st_uid != os.geteuid()
            or a.st_mode & 0o077 or fingerprint(os.lstat(name)) != fingerprint(a)):
        raise _KDSafety('recovery')
    return fingerprint(a)


def _kd_ours(data, old, new):
    # A torn positional write can contain any mixture of the old/new bytes.
    return (data == old or data == new or
            all(c == a or c == b for c,a,b in zip(data,old,new)))


def _kd_rollback(f, path, log, name, expected, through=None):
    """Restore only a verified pending transaction on this exact inode.
    Preflight the entire journal and every target before restoring even one.
    The log remains in place until a verified restore is durable.
    """
    _kd_same(f,path,expected)
    log_id = _kd_log_id(log,name)
    state = fingerprint(os.fstat(f.fileno()))
    def touched():
        # A live rollback knows exactly how far the write got. Never revert
        # an external change in a later, still-untouched record, even if it
        # happens to match our intended replacement. After a crash preflight
        # the whole log, as the last pwrite may have been torn.
        for record in _kd_records(log,path,expected):
            if through is None or record[0] <= through:
                yield record

    for at,old,new in touched():
        if not _kd_ours(_kd_bytes(f,at,len(old)),old,new):
            raise _KDSafety('recovery')
    if log_id != _kd_log_id(log,name) or state != fingerprint(os.fstat(f.fileno())):
        raise _KDSafety('recovery')
    _kd_same(f,path,expected)
    for at,old,new in touched():
        now = _kd_bytes(f,at,len(old))
        if not _kd_ours(now,old,new):
            raise _KDSafety('recovery')
        if now != old:
            _kd_put(f.fileno(),at,old)
    os.fsync(f.fileno())
    for at,old,new in touched():
        if _kd_bytes(f,at,len(old)) != old:
            raise _KDSafety('recovery')
    _kd_same(f,path,expected)
    if log_id != _kd_log_id(log,name):
        raise _KDSafety('recovery')
    os.unlink(name)
    _kd_sync_dir(path)


def _kd_recover(path):
    if not os.path.isabs(path):
        raise _KDSafety('unsafe')
    name = _kd_journal(path)
    if not _kd_exists(name):
        return dict(ok=True,recovered=False)
    try:
        with _kd_target(path) as f:
            if not _kd_exists(name):
                return dict(ok=True,recovered=False)
            if not stat.S_ISREG(os.lstat(name).st_mode):
                raise _KDSafety('recovery')
            with os.fdopen(os.open(name,os.O_RDONLY | NOFOLLOW),'rb',buffering=0) as log:
                _kd_rollback(f,path,log,name,fingerprint(os.fstat(f.fileno())))
        return dict(ok=True,recovered=True)
    except _KDSafety:
        raise
    except Exception:
        raise _KDSafety('recovery')


class _KDView:
    """Read-only projection of the new file from original and journal data.
    Only the byte ranges requested by the sparse line counters are touched.
    """
    def __init__(self, job):
        self.job, self.pos = job, 0

    def seek(self, pos):
        self.pos = pos

    def read(self, n):
        a, b = self.pos, self.pos+n
        self.pos = b
        data = bytearray(_kd_bytes(self.job.old,a,n))
        entries = self.job.offsets
        i = max(0,bisect_right(entries,(a,1 << 64,1 << 64))-1)
        while i < len(entries):
            x,y,loc = entries[i]
            if x >= b:
                break
            lo,hi = max(a,x),min(y,b)
            if hi > lo:
                data[lo-a:hi-a] = _kd_bytes(self.job.out,loc+lo-x,hi-lo)
            i += 1
        return bytes(data)


class _KDInPlace(_KiteMerge):
    def begin(self, req):
        self.path = path = req['path']
        if not os.path.isabs(path) or req['newSize'] != req['size']:
            raise ValueError()
        self.old = _kd_target(path)
        self.original = fingerprint(os.fstat(self.old.fileno()))
        self.size = self.total = self.original[2]
        if (req['size'] != self.size or int(req['mtime']) != self.original[3]//1000000000 or
                req.get('id') not in ('',None,_kd_identity(path,self.original))):
            raise Changed()
        self.verify()
        self.name = _kd_journal(path)
        if _kd_exists(self.name):
            raise _KDSafety('recovery')
        _kd_sync_dir(path)
        fd,self.temp = tempfile.mkstemp(dir=os.path.dirname(path), prefix='.kitedesk-', suffix='.txn')
        self.out = os.fdopen(fd,'w+b',buffering=0)
        header = _kd_header(path,self.original)
        _kd_write(self.out,header)
        self.digest = hashlib.sha256(header)
        self.offsets = []
        self.pos = self.written = 0
        self.progress = Progress(max(1,self.total))
        return dict(ok=True,tx=self.token,inplace=True)

    def emit(self, data):
        if self.pos + len(data) > self.total:
            raise ValueError()
        for i in range(0,len(data),_KD_RECORD):
            new = data[i:i+_KD_RECORD]
            start = self.pos
            self.pos += len(new)
            old = _kd_bytes(self.old,start,len(new))
            if old == new:
                continue
            a, b = 0,len(new)
            while a < b and old[a] == new[a]:
                a += 1
            while b > a and old[b-1] == new[b-1]:
                b -= 1
            field = _KD_FIELD.pack(start+a,b-a)
            packet = field + old[a:b] + new[a:b]
            location = self.out.tell() + len(field) + b-a
            _kd_write(self.out,packet)
            self.digest.update(packet)
            self.offsets.append((start+a,start+b,location))
            self.written += b-a

    def copy_until(self,end):
        if not self.cursor <= end <= self.size or self.pos + end-self.cursor > self.total:
            raise ValueError()
        if self.pos == self.cursor:
            # The common case, even on a 50 GiB file: skip the entire gap.
            self.pos = self.cursor = end
            return
        # Net size may be unchanged despite separate insertions and deletions.
        # Only the shifted interval needs undo bytes. No file-sized snapshot.
        while self.cursor < end:
            n = min(end-self.cursor,_KD_RECORD)
            self.emit(_kd_bytes(self.old,self.cursor,n))
            self.cursor += n
            self.progress.report(self.pos)

    def prepare(self):
        if self.ready:
            raise ValueError()
        self.verify()
        self.copy_until(self.size)
        if self.pos != self.total:
            raise ValueError()
        self.verify_temp()
        _kd_write(self.out,self.digest.digest())
        os.fsync(self.out.fileno())
        self.sealed = fingerprint(os.fstat(self.out.fileno()))
        self.plan = None
        try:
            self.plan = prepare_equal_index(self.old,_KDView(self),self.path,self.changes,self.original)
        except Exception:
            # Cache availability must never weaken protection of file bytes.
            self.plan = None
        self.verify()
        self.ready = True
        return dict(ok=True,uploaded=self.uploaded,inplace=True,written=self.written,journalBytes=self.sealed[2])

    def publish(self):
        if not self.ready:
            raise ValueError()
        self.verify_temp()
        if fingerprint(os.fstat(self.out.fileno())) != self.sealed:
            raise Changed()
        # Complete validation before linking the durable undo record.
        for at,old,new in _kd_records(self.out,self.path,self.original):
            if _kd_bytes(self.old,at,len(old)) != old:
                raise Changed()
        self.verify()
        if _kd_exists(self.name):
            raise _KDSafety('recovery')
        # Hard linking gives exclusive installation without replacing a pending
        # log. Unsupported links or directory sync fail before the first write.
        os.link(self.temp,self.name)
        os.unlink(self.temp)
        self.temp = None
        _kd_sync_dir(self.path)
        log_id = _kd_log_id(self.out,self.name)
        through = -1
        try:
            self.verify()
            _kd_same(self.old,self.path,self.original)
            for at,old,new in _kd_records(self.out,self.path,self.original):
                if _kd_bytes(self.old,at,len(old)) != old:
                    raise Changed()
                through = at
                _kd_put(self.old.fileno(),at,new)
            os.fsync(self.old.fileno())
            synced = fingerprint(os.fstat(self.old.fileno()))
            for at,old,new in _kd_records(self.out,self.path,self.original):
                if _kd_bytes(self.old,at,len(new)) != new:
                    raise Changed()
            _kd_same(self.old,self.path,self.original)
            info = fingerprint(os.fstat(self.old.fileno()))
            if synced != info:
                raise Changed()
            if log_id != _kd_log_id(self.out,self.name):
                raise _KDSafety('recovery')
        except Exception:
            try:
                _kd_rollback(self.old,self.path,self.out,self.name,self.original,through)
            except Exception:
                raise _KDSafety('recovery')
            raise
        # The final disappearance of the log is the commit point. No success
        # response is sent before both file and directory have been synced.
        try:
            os.unlink(self.name)
            _kd_sync_dir(self.path)
        except Exception:
            raise _KDSafety('uncertain')
        result = dict(ok=True,inplace=True,cloned=False,id=_kd_identity(self.path,info),
                      size=info[2],mtime=info[3]//1000000000,uploaded=self.uploaded,
                      written=self.written,journalBytes=self.sealed[2],mode='missing',scanned=0)
        try:
            if self.plan is not None and fingerprint(os.lstat(self.path)) == info:
                result.update(finish_equal_index(self.plan,self.path,info))
        except Exception:
            pass
        return result


def _kd_discard():
    global _kd_pending
    transaction, _kd_pending = _kd_pending, None
    if transaction:
        transaction.close()


def save_request(req):
    global _kd_pending
    op = req['op']
    try:
        if op == 'saveRecover':
            if _kd_pending:
                return dict(ok=False,error='busy')
            return _kd_recover(req['path'])
        if op == 'saveBegin':
            if _kd_pending:
                raise ValueError()
            _kd_pending = _KDInPlace() if req['newSize'] == req['size'] else _KiteMerge()
            return _kd_pending.begin(req)
        job = _kd_pending
        if job is None or job.token != req.get('tx'):
            return dict(ok=False, error='invalid')
        if op == 'savePart':
            return job.part(req)
        if op == 'saveReady':
            return job.prepare()
        if op == 'saveCommit':
            result = job.publish()
        elif op == 'saveAbort':
            result = dict(ok=True)
        else:
            raise ValueError()
    except _KDSafety as problem:
        result = dict(ok=False,error=str(problem))
    except (Changed, FileNotFoundError, NotADirectoryError):
        result = dict(ok=False,error='changed')
    except BrokenPipeError:
        _kd_discard()
        raise
    except Exception:
        result = dict(ok=False,error='failed')
    _kd_discard()
    return result


def _kd_stop(signum, frame):
    raise SystemExit(0)


atexit.register(_kd_discard)
for _kd_sig in (signal.SIGHUP, signal.SIGTERM):
    signal.signal(_kd_sig, _kd_stop)
