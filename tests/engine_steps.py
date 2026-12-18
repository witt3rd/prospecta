"""Inspect the production program ABI with explicit synthetic receipts."""
import json

from prospecta._engine import Program


class Steps(Program):
    def __init__(self, command, payload, bank='trial'):
        super().__init__(command, payload, bank)

    def expect(self, op):
        instruction = self.inspect()
        assert instruction['op'] == op, instruction
        return instruction

    def advance(self, op, **receipt):
        instruction = self.expect(op)
        self.resume(**receipt)
        return instruction

    def reply(self, status=200):
        result = self.expect('reply')
        assert result['status'] == status
        return json.loads(result['body']) if status == 200 else result['body']
