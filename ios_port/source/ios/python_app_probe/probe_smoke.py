# -*- coding: utf-8 -*-
"""Own Python 2.7 smoke: no game data, filesystem writes, network or site."""
import sys
import codecs
import encodings
import origins_probe

assert sys.version_info[:3] == (2, 7, 18)
assert '_codecs' in sys.builtin_module_names
assert 'site' not in sys.modules
assert len(sys.path) == 2
text = u'Árvíztűrő tükörfúrógép \U0001f600'
encoded = codecs.encode(text, 'utf-8', 'strict')
decoded = codecs.decode(encoded, 'utf-8', 'strict')
assert decoded == text
assert origins_probe.echo_unicode(decoded) == text
assert origins_probe.add(19, 23) == 42
module_set = getattr(sys, '_origins_probe_module_set', 'core')
assert module_set in ('core', 'base7')
base7_passed = False
if module_set == 'base7':
    # Direct native APIs only; no extra stdlib wrapper or additional C++ calls.
    import math
    import _struct
    import binascii
    import _collections
    import itertools
    import _functools
    import zlib
    for name in ('math', '_struct', 'binascii', '_collections', 'itertools',
                 '_functools', 'zlib'):
        assert name in sys.builtin_module_names
    assert math.sqrt(81.0) == 9.0 and abs(math.hypot(3.0, 4.0) - 5.0) < 1e-12
    try:
        math.sqrt(-1.0)
    except ValueError:
        pass
    else:
        raise AssertionError('math domain exception missing')
    binary = '\x00\x01\x7f\x80\xffOrigins\x00'
    packed = _struct.pack('>Ih', 0x12345678, -1234)
    assert packed == '\x12\x34\x56\x78\xfb\x2e'
    assert _struct.unpack('>Ih', packed) == (0x12345678, -1234)
    assert binascii.unhexlify(binascii.hexlify(binary)) == binary
    assert binascii.a2b_base64(binascii.b2a_base64(binary)) == binary
    assert (binascii.crc32('123456789') & 0xffffffff) == 0xcbf43926
    queue = _collections.deque([1, 2, 3])
    queue.appendleft(0)
    assert queue.pop() == 3 and list(queue) == [0, 1, 2]
    assert list(itertools.islice(itertools.chain((0, 1), (2, 3, 4)), 1, 4)) == [1, 2, 3]
    assert _functools.partial(pow, 2)(5) == 32
    assert zlib.decompress(zlib.compress(binary)) == binary
    assert (zlib.crc32('123456789') & 0xffffffff) == 0xcbf43926
    base7_passed = True
RESULT = {'passed': True, 'utf8_bytes': len(encoded), 'unicode_units': len(text),
          'imports': 'sys, codecs, encodings, origins_probe', 'bridge_calls': 2,
          'module_set': module_set, 'base7_passed': base7_passed,
          'native_checks': 'math, _struct, binascii, _collections, itertools, _functools, zlib'
                           if base7_passed else ''}
