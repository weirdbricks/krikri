# #2731 - core filter failures are misreported as unknown filters

- Issue: https://github.com/weirdbricks/krikri/issues/2731

**What diverged.** A core filter that ran and raised lost Ansible's plugin
wrapper. Real reports `The filter plugin 'ansible.builtin.<name>' failed:
<filter message>` (inside the task-argument chain that adds `Finalization of
task args for '<module>' failed: Error while resolving value for '<param>':
...`), while krikri reported the engine-only filters (`root`, `items`,
`wordwrap`) as `Syntax error in template: No filter named '<name>'.` - the
task-argument evaluator fell back to the hand-rolled `FilterEngine`, which
does not implement those names, because the engine's `TemplateError` carried
no plugin wrapper. `dict2items` (a name the hand-rolled chain does implement)
surfaced the raw engine text as `Action failed: line 0: dict2items requires a
dictionary, got <class 'list'> instead.`, and a `.j2` template prefixed
`Failed to render template: line 0: root() can only be used on numbers`.

The registrations now raise the wrapper itself, with the wording 2.21.6
prints: `root()` appends its Python cause (`must be real number, not str`,
`math domain error`), `dict2items`/`items2dict` name the lazy container class
(`_AnsibleLazyTemplateList`/`_AnsibleLazyTemplateDict`), and `items` is
re-registered over jinja2's own block so its `Can only get item pairs from a
mapping.` failure carries the wrapper too.

**Fixture.** One task per filter failure shape, each `ignore_errors: true` so
all five are recorded, plus a template file for the `.j2` path. `expected.out`
is real ansible-core 2.21.6.
