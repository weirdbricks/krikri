# #2368 - galaxyproject.postfix prints an extra INJECT_FACTS_AS_VARS block

Issue: https://github.com/weirdbricks/krikri/issues/2368

Role: `galaxyproject.postfix` (round `logs___1796487818`), whose
`defaults/main.yml` stacks three OS flags:

```yaml
__postfix_debian: "{{ ansible_os_family == 'Debian' }}"
__postfix_redhat: "{{ ansible_os_family == 'RedHat' }}"
__postfix_smartos: "{{ ansible_os_family == 'Solaris' and ansible_distribution == 'SmartOS' }}"
__postfix_os: "{{ 'smartos' if __postfix_smartos else ansible_os_family | lower }}"
```

Real printed ONE block, Origin'd at `__postfix_smartos`'s declaration (14:20):
the include task's `with_first_found` loop source renders `__postfix_os`,
whose conditional reads the test value `__postfix_smartos` first - that
value's own template is what names `ansible_os_family`, and it is the
templating operation's first fact access. The `else` arm's own
`ansible_os_family | lower` is the same operation's LATER access, so real
kept no block for it, and the later template render of the same default
re-read nothing new that the Display-level de-duplication had not already
seen.

krikri's template-file probe attributed the render to `__postfix_os`'s own
declaration instead (15:15), because a stored value whose text names a fact
directly was Origin'd at itself without asking which read the render makes
FIRST - so `main.cf.j2`'s `{% for opt in __postfix_config_merged | sort %}`
printed a second, extra block. The probe now walks a value's unconditional
reads in render order and lets the first fact-bearing one win, which is the
same rule the conditional-leaf case (issue #2193) already followed for text
that names no fact directly.

## Fixture

`roles/` carries the role's `defaults/main.yml` and `templates/main.cf.j2`
verbatim from the round. The tasks are trimmed to the two that reproduce it:
the verbatim `Include preinstallation tasks` task, and the template task
reduced to the `main.cf` loop item, with no `notify:` (a handler stub would
need a real service restart). `preinstall_debian.yml` keeps its name (the
loop source picks it by `__postfix_os`) and becomes a `debug` stub, since the
real one installs packages. `postfix_config_dir` is pointed at the scratch
directory so the render can be written.

`expected.out` was captured from real ansible-core 2.21.6.
