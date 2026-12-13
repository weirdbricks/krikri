# #2553 - dnf5 alias spellings must overwrite their canonical options

- Issue: https://github.com/weirdbricks/krikri/issues/2553
- Class: output gap (wrong validation order/result, missing or spurious
  alias warning)

**What diverged.** ansible-core's AnsibleModule resolves aliases with
`_handle_aliases` before any check: a PRESENT alias spelling overwrites
its canonical option's value (and null marker), no matter where the two
keys sit in the task's args, while both keys stay in the params dict.
krikri's controller-side argspec validation (`ArgspecValidator`) built
its canonical view by walking the wire params in order and letting the
later spelling win, and the plugin-side dnf/dnf5/yum gate kept the
canonical value whenever it was present at all. On 2.21.6 that made:

- `expire-cache: true` beside `update_cache: nope` fail the bool
  conversion on `update_cache` (real type-checks the alias's `true` and
  reaches the module body), and the reverse pass where real fails;
- `pkg: htop` beside a space-separated `name: "vim zed"` fail the
  space-separated-name sanity check (real checks `htop`);
- `pkg: htop` beside a dict `name: {a: b}` fail the dict/list coercion
  (real checks the scalar pkg) - and the reverse still fail, as real
  does;
- a dict `list: {a: b}` query hit the space-separated-name check,
  because krikri concatenated a non-array `list:` into the package
  names (real's `YumDnf.names` only ever holds `name:`);
- a task spelling ONLY `pkg:` emit "Both option name and its alias pkg
  are set.", because the plugin warning snapshot ran after the fold
  that added `name` (real warns only when both spellings were given);
- a null `enable_plugin`/`disable_plugin` skip the NoneType list gate
  (dnf5's spec has six `type: list` options, not four) and fall through
  to the libdnf5 bootstrap.

**Fixture.** Ten localhost `ansible.builtin.dnf5` tasks, each
registered and dumped, pinning validation and warning order: alias-wins
and canonical-wins pairs for `expire-cache`/`update_cache` and
`pkg`/`name` (space-separated and dict), a `pkg:`-only task (no
warning), a dict `list:` query, a null `pkg`, and two null-list
ordering tasks (`enablerepo`/`disablerepo`, then
`enable_plugin`/`disable_plugin`) that pin the spec's own option order
in the NoneType message. Every task stops at
argument validation or at dnf5.py's libdnf5 import gate before any
transaction, so the case replays on a host with neither dnf5 nor
python3-libdnf5 (`auto_install_module_deps: false` keeps the bootstrap
from shelling `dnf install`). `expected.out` was captured from real
ansible-core 2.21.6 via `bin/krikri-capture-case`.
