"""Legacy in-process client port for the compiled command ABI.

Only the host can provide a caller's existing psycopg pool and embed callback.
SQL, transaction commands, the next effect, and all results come from Lean.
Do not interpret user-supplied JSON as instructions.
"""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
import ctypes as c
import json

from ._core_ffi import load_core_library


class Program:
    def __init__(self, command, payload, bank):
        lib = self.lib = load_core_library()
        ptr, size, text = c.c_void_p, c.c_size_t, c.c_char_p
        lib.engine_start.argtypes = [text, text, ptr, size, c.c_uint32, c.c_bool]
        lib.engine_start.restype = ptr
        lib.engine_inspect.argtypes = [ptr]
        lib.engine_inspect.restype = ptr
        lib.engine_child.argtypes = [ptr, size]
        lib.engine_child.restype = ptr
        lib.engine_advance.argtypes = [ptr, c.c_bool, text, c.POINTER(text), size, size, c.c_uint32]
        lib.engine_advance.restype = ptr
        for fn in (lib.engine_drop, lib.jmin_free, lib.prospecta_core_free):
            fn.argtypes = [ptr]
            fn.restype = None
        lib.jmin_serialize.argtypes = [ptr]
        lib.jmin_serialize.restype = ptr
        raw = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
        self.program = lib.engine_start(command.encode(), bank.encode(), raw, len(raw), 0, False)
        if not self.program:
            raise RuntimeError('engine initialization failed')

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.lib.engine_drop(self.program)
        self.program = None

    def child(self, index):
        child = object.__new__(Program)
        child.lib = self.lib
        child.program = self.lib.engine_child(self.program, index)
        return child

    def inspect(self):
        view = self.lib.engine_inspect(self.program)
        raw = self.lib.jmin_serialize(view)
        try:
            if not raw:
                raise RuntimeError('invalid engine instruction')
            return json.loads(c.string_at(raw))
        finally:
            self.lib.prospecta_core_free(raw)
            self.lib.jmin_free(view)

    def resume(self, *, success=True, tag='', rows=(), value=0):
        width = len(rows[0]) if rows else 0
        if any(len(row) != width for row in rows):
            raise ValueError('inconsistent receipt width')
        data = [x.encode() if isinstance(x, str) else x for row in rows for x in row]
        cells = (c.c_char_p * len(data))(*data)
        self.program = self.lib.engine_advance(self.program, success, tag.encode(), cells, len(rows), width, value)


def _sql(conn, step, *, scripts=False):
    # Use libpq's native $n placeholders and text format. No SQL substitution,
    # implicit Python transactions or type coercion of opaque host revisions.
    from psycopg.pq import ExecStatus
    args = [None if v is None else v.encode() for v in step['params']]
    sql = step['text'].encode()
    r = conn.pgconn.exec_(sql) if scripts and not args else conn.pgconn.exec_params(sql, args)
    if r.status not in (ExecStatus.COMMAND_OK, ExecStatus.TUPLES_OK):
        return {'success': False}
    return dict(tag=r.command_status.decode(), rows=[
        [r.get_value(i, j) for j in range(r.nfields)] for i in range(r.ntuples)])


def session(database_url, command, *, catalog=None, scope=None, **payload):
    """Run a SQL-only command on one dedicated autocommit session."""
    import time
    import psycopg

    with psycopg.connect(database_url, autocommit=True) as conn, Program(command, payload, scope or '') as program:
        while True:
            step = program.inspect()
            if step['op'] == 'reply':
                if step['status'] == 403:
                    from prospecta.db.schema import SchemaError
                    raise SchemaError(step['body'])
                if step['status'] != 200:
                    raise RuntimeError(step['body'])
                return json.loads(step['body'])
            if step['op'] == 'migrations' and catalog is not None:
                program.resume(rows=catalog)
            elif step['op'] == 'sleep':
                time.sleep(step['ms'] / 1000)
                program.resume()
            elif step['op'] == 'sql':
                program.resume(**_sql(conn, step, scripts=catalog is not None))
            else:
                raise RuntimeError('unsupported session effect')


def _drive(program, memory, settings):
    from .db.queries import _vec_literal
    with ExitStack() as stack:
        conn = None
        while True:
            step = program.inspect()
            op = step['op']
            if op == 'reply':
                if step['status'] != 200:
                    raise RuntimeError(step['body'])
                return step['body']
            if op == 'sources':
                program.resume(tag=settings[0], rows=[settings[1:]])
            elif op == 'sql':
                if conn is None:
                    conn = stack.enter_context(memory._pool.connection())
                program.resume(**_sql(conn, step))
            elif op == 'embed':
                try:
                    vectors = list(memory._embed(step['texts']))
                    width = len(vectors[0])
                    if not all(len(v) == width for v in vectors):
                        raise ValueError('inconsistent vector widths')
                    rows = [[_vec_literal(v)] for v in vectors]
                except Exception:
                    program.resume(success=False)
                else:
                    program.resume(rows=rows, value=width)
            elif op == 'parallel' and step['timeout'] == 0:
                stack.close()  # release the enumeration connection before jobs borrow
                conn = None
                def run(child):
                    try:
                        return ['ok', _drive(child, memory, settings)]
                    except Exception:
                        return ['failed', None]
                with ExitStack() as children:
                    jobs = [children.enter_context(program.child(i)) for i in range(step['count'])]
                    with ThreadPoolExecutor(min(memory._pool.max_size, step['workers'])) as workers:
                        program.resume(rows=list(workers.map(run, jobs)))
            else:
                raise RuntimeError(f'unsupported embedded effect: {op}')


def invoke(memory, command, payload, settings):
    with Program(command, payload, memory._default_bank_id) as program:
        return json.loads(_drive(program, memory, settings))
