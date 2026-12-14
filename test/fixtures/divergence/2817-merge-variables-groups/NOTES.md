# #2817 - community.general.merge_variables ignored `groups` and `pattern_type`

- Issue: https://github.com/weirdbricks/krikri/issues/2817

**What diverged.** 12.5.0's merge_variables declares `pattern_type` with
`choices: [prefix, suffix, regex]` (default `regex`) and `groups` (`type:
list, elements: str`, no default). krikri hard-coded regex matching and never
read `groups`, so `pattern_type='prefix'`/`'suffix'` still matched by regex,
an invalid `pattern_type` was accepted where ansible-core's config manager
refuses it, and a `groups=[...]` lookup returned the calling host's own
merge where real merges across hosts.

Two real behaviours are pinned deliberately. The option is validated by
ansible-core before the plugin body runs, in DOCUMENTATION order, where
`pattern_type` is declared above `override` and `groups` between `override`
and `dict_merge` - so `pattern_type='bogus'` wins over `override='keep'`,
and a non-string scalar is stringified before the choices check (`5` fails
as `'5'`) while a container fails ensure_type. A non-list `groups` fails
ensure_type too, under its own option name. Every rejection's wording is
copied from real, including the `Valid values are: prefix, suffix, regex`
tail that only the innermost cause stanza carries.

With `groups` set, real walks `hostvars` in inventory order and, for every
host whose `group_names` intersects the option (or when `all` is named),
folds that host's own variable scope into ONE running result through the
same merger and strategies as the own-variable path. Consequences pinned
here: the merge order follows the inventory (h1, h2, h3), an empty list
falls back to the own-variable path, a group naming no host returns the
initial value untouched, and play-scope `vars:` never reach the cross-host
path (2.21.6's hostvars entries carry only the host's own scope). The
strategies apply between hosts exactly as between variables: `prepend`
orders the lists across hosts, `list_merge=merge` reports a cross-host index
conflict through `override`, and `dict_merge=deep`/`shallow` merge or
replace the per-host dicts.

**Fixture.** A three-host `localhost` inventory (`h1`/`h2` in `g_one`, `h3`
in `g_two`, per-host `x_list`/`x_d`/`x_lim` in `host_vars/`) with the pinned
community.general 12.5.0 plugin shipped in `envcoll/` (`env.txt` puts it on
`ANSIBLE_COLLECTIONS_PATH`). The play runs on `h1` only, so each task's
transcript is one host's while `hostvars` still carries all three. Tasks
pin every `pattern_type` value plus the invalid/non-string/container
rejections and their order against `override`, then `groups` with one, two,
all, no and a comma-string group name, the empty list, the play-scope
invisibility, the non-list rejection, and the strategy combinations.
`expected.out` is real ansible-core 2.21.6 with `PYTHONWARNINGS=ignore`
(this box's ansible import chain prints an unrelated
CryptographyDeprecationWarning on stderr).
