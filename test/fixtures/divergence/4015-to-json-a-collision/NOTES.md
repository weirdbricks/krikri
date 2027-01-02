# 4015 to_json a keyword collides with the piped value

Issue: https://github.com/weirdbricks/krikri/issues/4015

Real `to_json(a, profile=None, vault_to_text=..., preprocess_unsafe=..., **kwargs)`
binds the piped value to positional parameter `a`, so `to_json(a=1)` always
raises `to_json() got multiple values for argument 'a'` before `**kwargs`
reaches `JSONEncoder.__init__`. krikri's signature metadata lacked `a`, so it
reported the unexpected-keyword error instead.

`env.txt` sets `PYTHONWARNINGS=ignore`: this capture host's cryptography
package prints a DSA-deprecation warning from ansible's own `_ssh_agent`
import on startup, a library artifact not part of ansible's output.
