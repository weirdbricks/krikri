# 2149 - wcm_io_devops.aem_dispatcher: the tag a set_fact list leaf carried

- Issue: https://github.com/weirdbricks/krikri/issues/2149
- Role: `wcm_io_devops.aem_dispatcher` (ubuntu), round `round29935326`
- Evidence: `logs___1796114695/wcm_io_devops_aem_dispatcher/compare_cold.diff`

## What diverged

The round's PLAY RECAP area differs: real ansible prints two more
`INJECT_FACTS_AS_VARS` blocks than krikri, Origin'd at the role's
`tasks/tarball_name.yml:32:36` and `:37:34`:

```yaml
aem_dispatcher_tarball_tokens: "{{ aem_dispatcher_tarball_tokens + [aem_dispatcher_ssl_token] }}"
aem_dispatcher_tarball_name: "{{ aem_dispatcher_tarball_tokens | join('-') }}.tar.gz"
```

Neither template names an `ansible_*` fact. The tag they trip arrived with
the value: the list was built by the file's earlier `set_fact`, whose fifth
leaf is

```yaml
- "{{ ansible_architecture if aem_dispatcher_version is version('4.3.3', '>=')
  else ansible_architecture | regex_replace('_', '-') }}"
```

## Why

ansible-core tags the fact VALUES the cache injects, and a template's output
is that same tagged object whenever the expression hands it back unchanged:
a bare name read, an identity filter, or the arm of a conditional that
actually ran. The list literal therefore stores a tagged element, and the
list `+` in the next write hands that element through, so EVERY later
template that reads `aem_dispatcher_tarball_tokens` trips the deprecation at
its own Origin - the self-referencing rewrite, then the join.

Two properties of the write are what krikri missed, and both are pinned
here: a conditional leaf keeps the arm's own object (the taken arm, not the
other one), and a set_fact write that names itself templates against the
value the PREVIOUS write stored, so its provenance has to be answered one
generation back.

## Case

`playbook.yml` runs the round role's three variable writes verbatim. The
role's `shell: apachectl -v` above them only feeds `apache_version`, so the
play supplies the role's own values as vars and starts at the first write -
the divergence is entirely in the three writes below it. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
