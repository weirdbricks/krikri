# #2825 - constructed expressions lacked the host magic variables

- Issue: https://github.com/weirdbricks/krikri/issues/2825
- Class: inventory plugin (`constructed` expression variable view)

**What diverged.** Real's `Constructable` evaluates compose, groups and
keyed_groups against `Constructable.get_all_host_vars`, whose last step is
`Host#get_vars()` - `combine_vars(self.vars, self.get_magic_vars())` in
2.21.6. That view therefore carries `inventory_hostname`,
`inventory_hostname_short` and `group_names` (and, from `InventoryData.add_host`,
the `inventory_file`/`inventory_dir` of the source that first declared the
host). krikri handed the expressions the bare `host.vars`, so
`compose: {me: inventory_hostname}` produced nothing at all, and an inventory
line setting `inventory_hostname=override` made the expression see the
override instead of the host's real name.

**Root cause per name** (all live-verified against ansible-core 2.21.6 with
`ansible-inventory --list` and `ansible-playbook`):

| name | at constructed time |
| --- | --- |
| `inventory_hostname` | the host's name; beats an inventory var of the same name |
| `inventory_hostname_short` | everything before the first dot (`web.example.com` -> `web`) |
| `group_names` | the host's groups, `all` excluded, sorted; `["ungrouped"]` for a host that belongs to none |
| `inventory_dir` | `basedir()` of the FIRST source that declared the host; an ordinary var, so an inventory var of that name wins over it |
| `inventory_file` | same source, verbatim |
| `groups` | **undefined** - real's magic generation does not include it, so `compose` skips the var under `strict: false` and fails the source under `strict: true` (`Could not set grps for host app1: 'groups' is undefined`) |
| `ansible_host` | **undefined** unless the inventory declares it: real synthesises it in `VariableManager`, never on the Host |
| `playbook_dir` | **undefined** for the same reason |

**Fix.** `InventoryPlugins.constructed_expression_vars` builds that view (host
vars with the three magic keys layered on top, magic winning, plus the
defaulted `inventory_file`/`inventory_dir` pair) and every constructed
expression - compose, groups, keyed_groups `key` and its templated
`parent_group` - is evaluated against it. `groups:` and `keyed_groups:` get
one snapshot per host taken after compose, which is real's own
(`fetch_hostvars=False`): a group the same source creates is not visible to
its own conditions, not even through `group_names` (verified: `groups: {a:
true, b: "'a' in group_names"}` creates only `a`, and `keyed_groups: [{key:
group_names}]` sees the pre-`groups:` membership).

**This case.** `inventory.ini/` is the issue's directory inventory:
`00-hosts.ini` ([app] with a plain and a dotted host), `01-constructed.yml`
(strict false: one compose var per name, a `groups:` condition per name, and
keyed_groups keyed on `inventory_hostname`/`group_names`/`groups`) and
`02-constructed-strict.yml` (strict true, composing `groups`, which real
rejects as undefined). The playbook prints each composed var and
`group_names`, so the transcript pins every value, both undefined names and
the strict failure block. Captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; `env.txt` silences this capture machine's own
cryptography deprecation warning, which krikri cannot emit (see the corpus
README).
