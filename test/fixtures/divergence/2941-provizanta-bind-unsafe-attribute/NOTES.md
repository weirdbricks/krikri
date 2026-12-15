# #2941 - a template's dunder read fails with a miss instead of jinja's sandbox refusal

- Issue: https://github.com/weirdbricks/krikri/issues/2941

**What diverged.** `provizanta.bind`'s `named.conf.options.j2` asks each option's
value for `v.__class__.__name__` (to tell a YAML bool from a string). Real
ansible renders through Jinja2's `SandboxedEnvironment`, whose `getattr` asks
`getattr(obj, attribute)` FIRST and only consults `is_safe_attribute` once that
succeeded. `__class__` really exists on the str a role variable holds, so the
read is the sandbox refusal:

```
access to attribute '__class__' of '_AnsibleTaggedStr' object is unsafe.
```

krikri-jinja has no sandbox model at all: every unresolvable attribute becomes
Jinja's missing-attribute marker, which ansible words
`object of type 'str' has no attribute '__class__'`. The wrong wording reaches
all three places the task prints it (`[ERROR]`, the `<<< caused by >>>` chain
and the `failed:` payload's `msg`).

The refusal is a distinct branch, not a wording of the miss: only a name the
owner's type really carries takes it. `v._private`, `v.__dict__` and an int's
`__len__` are plain `AttributeError`s in real and keep the has-no-attribute
wording - the guarded idioms (`| default(...)`, `is defined`) keep answering
because the refusal is a lazy undefined there too.

**Fixture.** The role's `configure zones` loop verbatim (`become`, `notify`,
`group` and `validate` stripped - host state the scratch replay has none of),
both templates byte-for-byte from the role, and its `defaults/main.yml` with the
two directories pointed at the scratch tree. The first loop item succeeds
(`dns_zones` is empty, so `named.conf.local.j2`'s `v.__class__` calls never run)
and the second fails on the options template, exactly as the round did.

**Capture note.** `env -u ANSIBLE_GATHERING -u ANSIBLE_CACHE_PLUGIN
-u ANSIBLE_CACHE_PLUGIN_CONNECTION`, `ANSIBLE_NOCOLOR=1`, pinned interpreter in
`inventory.ini` - the tool's usual rules. Nothing else was adapted.
