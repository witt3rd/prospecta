"""Read the same generated vocabulary embedded in the Lean engine."""
from pathlib import Path

_words = Path(__file__).with_name('common_words.txt')
if not _words.is_file():
    _words = _words.parent.parent / 'spec' / 'ProspectaSpec' / 'Expand' / 'common_words.txt'
COMMON_WORDS = frozenset(_words.read_text(encoding='ascii').split())
