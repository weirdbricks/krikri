# #2192 - docker_image's sub-spec walk crashes on a native scalar `pull:`

- Issue: https://github.com/weirdbricks/krikri/issues/2192
- Role: `drwahl.grafana_containerized` (rocky), round `logs___1796178003`
- Class: output text - the task fails on both engines, on a different
  argument-spec verdict

**What diverged.** The role's first task passes the role's old boolean to
`community.docker.docker_image`'s `pull:`, which the pinned release
(5.2.1) types as a dict. Real ansible reported

```
[ERROR]: Task failed: Module failed: argument of type 'bool' is not iterable
```

while krikri printed

```
[ERROR]: Task failed: Module failed: dictionary requested, could not parse JSON or key=value
```

Both engines' `fatal:` line repeated their message.

**Why krikri had it wrong.** ansible-core validates a dict-typed option
twice: `_validate_argument_types` records `check_type_dict`'s "dictionary
requested, could not parse JSON or key=value" as a *collected* error, and
then `_validate_sub_spec` walks the option's own `options:` sub-spec and
tests membership on the value (`set_fallbacks`' `param not in parameters`).
A native bool is not iterable, so that test raises TypeError with no
handler around it: the collected errors are discarded and the crash text
becomes the whole module failure, wrapped by the module API as
"Module failed: <e>". krikri only modelled the collected type error, and
its no_log walk reported that text first. The same crash shape applies to
a native int or float, and to a list of them on a dict-typed option; a
type=list/elements=dict option's non-dict members never reach the walk
(check_type_list drops them), and a plain string stays iterable, so those
keep the collected wording.

**Fix.** `ArgspecValidator` gained a sub-spec iterability pass that runs
ahead of the no_log walk (a crash outranks every collected error),
rebuilding the native type from the parser's non-string marker captures
and returning the module API's own crash text. Such a failure is flagged
`module_crash?`: it is never censored by fail_json's remove_values and it
carries no bootstrap param deprecations, like any uncaught module
exception.

**Fixture.** The failing task is copied verbatim from
`tasks/main.yml`, with the role's `defaults/main.yml` values the two
specs read supplied as play vars (only the first task runs). The spec walk
crashes before the module body, so nothing pulls an image or needs a
docker daemon. `expected.out` was captured with `bin/krikri-capture-case`
from real ansible-core 2.21.6 plus community.docker 5.2.1, the collection
release the rounds install.

