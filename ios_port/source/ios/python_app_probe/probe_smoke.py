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
RESULT = {'passed': True, 'utf8_bytes': len(encoded), 'unicode_units': len(text),
          'imports': 'sys, codecs, encodings, origins_probe', 'bridge_calls': 2}
