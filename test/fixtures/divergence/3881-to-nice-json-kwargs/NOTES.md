# 3881 to_nice_json and to_json named parameters

Issue: https://github.com/weirdbricks/krikri/issues/3881

`to_nice_json(a, indent=4, sort_keys=True, **kwargs)` forwards its kwargs
to `to_json(a, profile=None, vault_to_text=..., preprocess_unsafe=..., **kwargs)`.
Those three named parameters are consumed by `to_json` before `json.dumps`:
the deprecated legacy flags are no-ops in 2.21.6 once accepted, a truthy
`profile` conflicts with either flag, and `profile` must resolve to an
ansible encoder profile. krikri's `to_nice_json` kwarg allowlist rejected
them as `JSONEncoder.__init__()` keywords and had no profile validation.

`env.txt` sets `PYTHONWARNINGS=ignore`: this capture host's cryptography
package prints a DSA-deprecation warning from ansible's own `_ssh_agent`
import on startup, a library artifact not part of ansible's output.
