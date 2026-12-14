# #2770 - items2dict loses integer key types

- Issue: https://github.com/weirdbricks/krikri/issues/2770

**What diverged.** `items2dict` builds a Python dict, so an integer key stays
an int. In a template that stringifies the dict real renders `{1: 'x'}`, while
the debug callback's `json.dumps` still quotes it (`{"1": "x"}`). krikri's
JSON model only has string keys, so `items2dict` stored `"1"` and the rendered
Python repr read `{'1': 'x'}`. The key now carries the engine's int-key
marker, which the Python-repr renderers decode to a bare int and the JSON/YAML
emitters keep quoted.

The issue also mentions `dict2items` over a mixed-key dict. A dict written as
a template literal (`{1: 'a', '2': 'b'}`) is pinned here and matches real; a
dict loaded from YAML reaches the filters with every key already stringified
by the loader, so only its all-integer-key workaround can recover int types.

**Fixture.** Renders the same items2dict result three ways (Python repr, JSON
wire, and the dict2items round trip) plus the mixed-key literal. `expected.out`
is real ansible-core 2.21.6.
