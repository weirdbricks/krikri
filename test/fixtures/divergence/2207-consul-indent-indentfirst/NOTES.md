# 2207 - indent's dropped `indentfirst` keyword

- Issue: https://github.com/weirdbricks/krikri/issues/2207
- Role: `Rheinwerk.update_consul_config` (rocky), round round29936591,
  krikri 0.9.3370.

## What diverged

`templates/etc/consul.d/services.json.j2` renders the role's services list
through `indent` with the keyword Jinja 2 called `indentfirst`:

```jinja
  {{ _consul.services|to_nice_json(indent=2)|indent(width=2,indentfirst=False)}}
```

Jinja 3 (the release ansible-core 2.21 ships) renamed `do_indent`'s
`indentfirst` keyword to `first` and kept no alias, so CPython rejects the
CALL before any of the filter body runs and real ansible stops the play at
"Create Consul Services Configuration":

    [ERROR]: Task failed: The filter plugin 'ansible.builtin.indent' failed: do_indent() got an unexpected keyword argument 'indentfirst'

    <<< caused by >>>

    The filter plugin 'ansible.builtin.indent' failed: do_indent() got an unexpected keyword argument 'indentfirst'
    Origin: <WORK>/templates/etc/consul.d/services.json.j2

krikri's own `indent` registration still accepted `indentfirst` as an alias
for `first` (a Jinja 2 leftover), so the task rendered `changed` and the play
ran on to the dnsmasq tasks, which failed on the missing service - a
completely different failure at a different task.

## Case

The role's "Create Consul Services Configuration" task is copied verbatim,
with the role's `defaults/main.yml` values as the play vars; the play stops
there, so no real host or root is involved. `--check` keeps the template's
`/etc/consul.d` destination untouched (the render fails first anyway).
