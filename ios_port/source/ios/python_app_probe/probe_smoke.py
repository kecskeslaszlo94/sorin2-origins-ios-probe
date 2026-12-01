# -*- coding: utf-8 -*-
"""Own Python 2.7 smoke; game_boot writes only to its approved sandbox temp."""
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
assert module_set in ('core', 'base7', 'game_boot')
base7_passed = False
game_boot_passed = False
gameplay_passed = False
game_boot_modules = ''
if module_set in ('base7', 'game_boot'):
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
if module_set == 'game_boot':
    import time
    import hashlib
    import random
    import io
    import tempfile
    import os
    import json
    import re
    import copy
    import weakref
    import string
    import traceback
    import operator
    import datetime
    # The source-justified minimap path needs these two real native modules.
    assert 'operator' in sys.builtin_module_names
    assert 'datetime' in sys.builtin_module_names
    assert operator.add(19, 23) == 42
    assert operator.itemgetter('value')({'value': 42}) == 42
    assert operator.methodcaller('upper')('probe') == 'PROBE'
    now = datetime.datetime.now()
    assert 1 <= now.year <= 9999 and 1 <= now.month <= 12
    assert datetime.date(now.year, now.month, now.day) == now.date()
    assert 0 <= now.hour < 24 and 0 <= now.minute < 60 and 0 <= now.second < 60
    assert 0 <= now.microsecond < 1000000
    assert operator.attrgetter('year')(now) == now.year
    assert datetime.datetime(2020, 2, 28) + datetime.timedelta(days=1) == datetime.datetime(2020, 2, 29)
    # Exercise the actual upstream fallback, not an OS-locale implementation.
    assert '_locale' not in sys.builtin_module_names and '_locale' not in sys.modules
    try:
        __import__('_locale')
    except ImportError:
        pass
    else:
        raise AssertionError('unexpected _locale module; C fallback was not tested')
    import locale
    import functools
    assert '_locale' not in sys.modules
    assert locale.setlocale(locale.LC_ALL) == 'C'
    assert locale.setlocale(locale.LC_ALL, 'C') == 'C'
    assert locale.localeconv()['decimal_point'] == '.'
    assert locale.strcoll('a', 'b') < 0 and locale.strxfrm('probe') == 'probe'
    assert locale.atof('1234.5') == 1234.5
    assert locale.format_string('%.2f', 1234.5, grouping=True) == '1234.50'
    try:
        locale.setlocale(locale.LC_ALL, 'hu_HU')
    except locale.Error:
        pass
    else:
        raise AssertionError('C fallback unexpectedly accepted an OS locale')
    assert functools.partial(operator.add, 19)(23) == 42
    gameplay_passed = True
    # JSON/re remain pure-Python, with no optional accelerator dependency.
    assert '_json' not in sys.builtin_module_names and '_json' not in sys.modules
    document = {'text': text, 'values': [0, 1.25, True, None]}
    json_ascii = json.dumps(document, ensure_ascii=True, sort_keys=True)
    assert all(ord(character) < 128 for character in json_ascii)
    assert json.loads(json_ascii) == document
    json_utf8 = json.dumps(document, ensure_ascii=False).encode('utf-8')
    assert json.loads(json_utf8) == document
    def unique_json_object(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError('duplicate JSON key')
            result[key] = value
        return result
    assert json.loads('{"key": 42}', object_pairs_hook=unique_json_object) == {'key': 42}
    try:
        json.loads('{"key": 1, "key": 2}', object_pairs_hook=unique_json_object)
    except ValueError:
        pass
    else:
        raise AssertionError('duplicate JSON key accepted')
    assert re.match(r'\A[0-9a-f]{64}\Z', 'a' * 64)
    assert not re.match(r'\A[0-9a-f]{64}\Z', 'A' * 64)
    assert re.sub(r'([a-z]+)-([0-9]+)', r'\2:\1', 'item-42') == '42:item'
    assert re.search(re.escape(text), text)
    original = {'nested': [1, 2]}
    shallow = copy.copy(original)
    deep = copy.deepcopy(original)
    assert shallow is not original and shallow['nested'] is original['nested']
    assert deep == original and deep['nested'] is not original['nested']
    class WeakTarget(object):
        pass
    target = WeakTarget()
    reference = weakref.ref(target)
    assert reference() is target
    del target
    assert reference() is None
    assert string.Template('$name/${count}').substitute(name='item', count=2) == 'item/2'
    try:
        raise ValueError('traceback-probe')
    except ValueError:
        formatted_traceback = traceback.format_exc()
    assert 'ValueError: traceback-probe' in formatted_traceback
    for name in ('json', 'json.decoder', 'json.encoder', 'json.scanner',
                 're', 'sre_compile', 'sre_parse', 'sre_constants',
                 'copy', 'weakref', 'string', 'traceback'):
        assert name in sys.modules and getattr(sys.modules[name], '__file__', None)
    for name in ('_sre', '_struct', '_weakref', 'sys', 'exceptions'):
        assert name in sys.builtin_module_names
    for name in ('time', '_random', '_md5', '_sha', '_sha256', '_sha512', '_io'):
        assert name in sys.builtin_module_names
    assert '_hashlib' not in sys.modules
    vectors = {
        'md5': '900150983cd24fb0d6963f7d28e17f72',
        'sha1': 'a9993e364706816aba3e25717850c26c9cd0d89d',
        'sha224': '23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7',
        'sha256': 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
        'sha384': 'cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7',
        'sha512': 'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f'
    }
    for name, expected in vectors.items():
        assert hashlib.new(name, 'abc').hexdigest() == expected
    assert time.time() > 0.0
    before_clock = time.clock()
    time.sleep(0.001)
    assert time.clock() >= before_clock
    assert time.strftime('%Y-%m-%d', time.gmtime(0)) == '1970-01-01'
    first = random.Random(123456)
    second = random.Random(123456)
    assert [first.random() for unused in range(8)] == [second.random() for unused in range(8)]
    assert 0 <= first.getrandbits(31) < (1 << 31)
    assert 3 <= first.randrange(3, 8) < 8
    assert len(os.urandom(16)) == 16
    assert 0.0 <= random.Random().random() < 1.0
    stream = io.BytesIO(binary)
    assert stream.read() == binary
    stream.close()
    try:
        stream.read()
    except ValueError:
        pass
    else:
        raise AssertionError('closed BytesIO did not fail')
    stream = io.StringIO(u'árvíz')
    assert stream.read() == u'árvíz'
    stream.close()
    approved_temp = getattr(sys, '_origins_probe_temp_dir', None)
    assert approved_temp and os.path.isdir(approved_temp)
    old_temp = tempfile.tempdir
    directory = None
    try:
        tempfile.tempdir = approved_temp
        directory = tempfile.mkdtemp(prefix='origins-python-probe-', dir=approved_temp)
        with tempfile.TemporaryFile(mode='w+b', dir=directory) as handle:
            handle.write(binary)
            handle.seek(0)
            assert handle.read() == binary
            handle.seek(0)
            handle.truncate(3)
            handle.seek(0)
            assert handle.read() == binary[:3]
        assert not os.listdir(directory)
    finally:
        tempfile.tempdir = old_temp
        if directory is not None:
            os.rmdir(directory)
    assert not os.path.exists(directory)
    loaded = []
    lib_root = os.path.realpath(sys.path[0]) + os.sep
    for name, module in sys.modules.items():
        path = getattr(module, '__file__', None)
        if path and name != __name__:
            assert os.path.realpath(path).startswith(lib_root)
            loaded.append(name)
    game_boot_modules = ', '.join(sorted(loaded))
    game_boot_passed = True
# Reject accidental imports from higher modes, including on a superset host lib.
next_native = ('time', '_random', '_md5', '_sha', '_sha256', '_sha512', '_io', 'operator', 'datetime')
if module_set == 'core':
    for name in ('math', '_struct', 'binascii', '_collections', 'itertools', '_functools', 'zlib') + next_native:
        assert name not in sys.modules
elif module_set == 'base7':
    for name in next_native:
        assert name not in sys.modules
RESULT = {'passed': True, 'utf8_bytes': len(encoded), 'unicode_units': len(text),
          'imports': 'sys, codecs, encodings, origins_probe', 'bridge_calls': 2,
          'module_set': module_set, 'base7_passed': base7_passed,
          'game_boot_passed': game_boot_passed, 'game_boot_modules': game_boot_modules,
          'gameplay_passed': gameplay_passed,
          'native_checks': 'math, _struct, binascii, _collections, itertools, _functools, zlib'
                           if base7_passed else ''}
