# 2354 - azavea.terraform

Issue: https://github.com/weirdbricks/krikri/issues/2354
Role: `azavea.terraform` (ubuntu, round `logs___1796434681`)

## What diverged

In check mode the role's `Download Terraform` task (`tasks/main.yml:14`)
failed real ansible with `object of type 'dict' has no attribute
'content'`; krikri reported `No first item, sequence was empty.` instead.
Everything else (the two `skipping:` lines, the RECAP counters, the exit
code) matched.

## Cause

The `uri` task that fills `terraform_checksums` has no check-mode support,
so a `--check` run skips it and the registered result is a dict without a
`content` key. The loop source reads `terraform_checksums.content`, then
`.split('\n') | select('search', 'linux_amd64') | list | first`.

ansible-core's templating turns the `content` miss into an undefined
MARKER that stops the chain right there, so the failure is the attribute
miss. krikri's lenient pipeline resolved the miss to its undefined
sentinel and kept applying the chain, so `select`/`list` built an empty
list and `first` raised `No first item, sequence was empty.` - a hard
filter failure that preempted the strict-undefined probe before it could
report the miss. The same shape in a plain string module arg
(`content: "{{ ... | first }}"`) diverged identically, through the
generic strict-span path.

Both emitters now ask the one shared decision
(`Krikri.consumed_miss_message`) for the verdict a lenient evaluation that
RAISED must report, so the miss wins whenever a miss signal fired in the
span; a genuine empty-sequence failure with no miss anywhere keeps its own
wording. Verified in check mode against ansible-core 2.21.6.

## Fixture

`playbook.yml` is the role's `tasks/main.yml` down to the failing task,
copied verbatim, with the role's `terraform_version` default pinned
inline. `--check` (in `flags.txt`) is what makes the `uri` task skip, so
the case can only be replayed in check mode; the skipped task means the
case needs no network and no real host.
