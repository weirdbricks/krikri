# #2805 - groupby residuals: integer attributes over dicts and pair storage warnings

- Issue: https://github.com/weirdbricks/krikri/issues/2805

**What diverged.** Two residuals found while fixing #2730.

1. `groupby(0)` over dicts. Jinja's `make_attrgetter` keeps an integer
   attribute as an integer path segment, so the lookup is `Environment.getitem`,
   not a string key lookup. On a dict ansible's lazy container misses with its
   own wording, `ansible._internal._templating._lazy_containers._AnsibleLazyTemplateDict
   object has no element 0`; krikri stringified the attribute and reported
   `object of type 'dict' has no attribute 0`. Over lists of lists both engines
   index, so that shape only has to keep working.

2. The `GroupTuple` storage-warning scan. Ansible warns only when a pair itself
   reaches variable storage: a bare `groupby` result, a stored single pair
   (`| first`, `[0]`), both warn; `[0][0]`, `[0].grouper` and `first | first`
   extract an element out of the pair and do not. The scan treated `| first` as
   a conversion (no warning) and had no notion of element extraction, so it
   missed the stored-pair warning and warned spuriously for the element shapes.

**Fixture.** Every shape from the issue: `groupby(0)` over a literal dict and a
dict variable (both fatal), over lists of lists (works, and warns because the
pairs reach task-arg storage), `groupby('grouper')` (works and warns) and
`groupby('list')` (fatal: comparing the nested lists compares their dicts,
`'<' not supported between instances of '_AnsibleLazyTemplateDict' and
'_AnsibleLazyTemplateDict'`), a groupby result stored through `set_fact`, a
single pair stored (bare `[0]` and `| first`), a pair element stored
(`[0][0]`, `[0].grouper`, `first | first`, no warning), and groups built from a
registered module result.

**Capture note.** On the capturing box `/usr/local/bin/ansible-playbook`
(python 3.13) prints a `CryptographyDeprecationWarning` from
`ansible/_internal/_ssh/_ssh_agent.py` on every start; every committed case
omits it, so `env.txt` pins `PYTHONWARNINGS=ignore`. Everything else is real
ansible-core 2.21.6's own transcript.
