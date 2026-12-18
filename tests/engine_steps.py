"""Test host: inspect one compiled engine instruction and supply its receipt.

This is deliberately not a server or SQL interpreter. Each test states exactly
which external effects it accepts, including the absence of a model call.
"""
import ctypes as c
import json

from prospecta._core_ffi import load_core_library


class Steps:
    def __init__(self, command, payload, bank='trial'):
        lib = self.lib = load_core_library()
        ptr, size, text = c.c_void_p, c.c_size_t, c.c_char_p
        lib.engine_start.argtypes = [text, text, ptr, size, c.c_uint32, c.c_bool]
        lib.engine_start.restype = ptr
        lib.engine_inspect.argtypes = [ptr]
        lib.engine_inspect.restype = ptr
        lib.engine_advance.argtypes = [ptr, c.c_bool, text, c.POINTER(text), size, size, c.c_uint32]
        lib.engine_advance.restype = ptr
        for fn in (lib.engine_drop, lib.jmin_free, lib.prospecta_core_free):
            fn.argtypes = [ptr]
            fn.restype = None
        lib.jmin_serialize.argtypes = [ptr]
        lib.jmin_serialize.restype = ptr
        raw = json.dumps(payload).encode()
        self.program = lib.engine_start(command.encode(), bank.encode(), raw, len(raw), 0, False)
        assert self.program

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.lib.engine_drop(self.program)

    def expect(self, op):
        view = self.lib.engine_inspect(self.program)
        raw = self.lib.jmin_serialize(view)
        try:
            instruction = json.loads(c.string_at(raw))
        finally:
            self.lib.prospecta_core_free(raw)
            self.lib.jmin_free(view)
        assert instruction['op'] == op, instruction
        return instruction

    def advance(self, op, *, success=True, tag='', rows=(), value=0):
        instruction = self.expect(op)
        width = len(rows[0]) if rows else 0
        assert all(len(row) == width for row in rows)
        data = [None if x is None else x.encode() for row in rows for x in row]
        cells = (c.c_char_p * len(data))(*data)
        self.program = self.lib.engine_advance(self.program, success, tag.encode(), cells, len(rows), width, value)
        return instruction

    def reply(self, status=200):
        result = self.expect('reply')
        assert result['status'] == status
        return json.loads(result['body']) if status == 200 else result['body']
