# #2922 - an unconvertible no_log value on a loop and on an include line

- Issue: https://github.com/weirdbricks/krikri/issues/2922
- Class: structured output (the warning and the censored payload's keys)

**What diverged.** A looped task must print the "Invalid no_log value" warning
and censor each item without a `changed` key; an `include_tasks:` line keeps
`"changed": false` in its censored payload.

**Why.** No module ran for the loop items, so there is no `changed` to keep,
while real's include result carries one before it is censored.
