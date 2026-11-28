# 1984 - a null role default breaks indent inside the template lookup

- Issue: https://github.com/weirdbricks/krikri/issues/1984
- Role: `Anthony25.kubernetes-ampache` (master, ubuntu), round round29931659,
  krikri 0.9.3234.

## What diverged

The role's `defaults/main.yml` declares `kubernetes_ampache_config:` with no
value, and `templates/configmap.yml.j2` renders it through `indent`:

```jinja
  ampache.cfg.php: |
    {{ kubernetes_ampache_config|indent }}
```

Upstream Jinja's `do_indent` runs `s += newline` before its splitlines pass,
so the null value raises Python's `TypeError` and real ansible stops at the
FIRST `with_items:` entry of "Install ampache" with

    [ERROR]: The filter plugin 'ansible.builtin.indent' failed: unsupported operand type(s) for +=: 'NoneType' and 'str'
    Origin: <unknown>

    invoke_lookup()

carrying that message alone in the fatal (no "Task failed:" prefix, no
`failed` key). The failure happens while `_invoke_lookup` templates the
`with_items:` terms, which is why the block has no source position.

krikri treated the filter plugin's failure as a lenient render gap: the
template lookup gave back the `.j2` source text (or `nil`), so the first item
became the literal `{{ ... }}` text and the task failed later, on the second
entry's `{{ v.mountpath }}` for the empty `kubernetes_ampache_music_volumes`
entry - a "Task failed:" chain naming an unrelated attribute.

## Case

The role's `defaults/main.yml`, `tasks/main.yml` and the three templates the
first task looks up are copied verbatim (the `cronjob`/`ingress` templates are
not: the run stops at the first task, and `kubernetes_ampache_setup_ingress`
is false anyway). `gather_facts: false` keeps the case independent of the
host's facts; the failing `command: kubectl apply -f -` never executes.
