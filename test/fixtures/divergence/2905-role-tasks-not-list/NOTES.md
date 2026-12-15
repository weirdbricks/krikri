# #2905 - a role tasks file that is not a list must be refused

- Issue: https://github.com/weirdbricks/krikri/issues/2905
- Role: a minimal `r1` whose `tasks/main.yml` is the bare scalar `hello`

**What diverged.** real's Role._load_role_data wraps
load_list_of_blocks' assertion into the "The tasks/main.yml file for
role 'r1' must contain a list of tasks: hello should be a list or None
but is <class ...Str'>" parser error, so the play never starts (rc=4,
empty stdout). krikri accepted the document, ran zero tasks and printed
an empty recap with rc=0, making a broken role look clean.
