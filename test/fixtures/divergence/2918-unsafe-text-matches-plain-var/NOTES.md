# #2918 - a plain variable whose text matches an !unsafe value is never templated

- Issue: https://github.com/weirdbricks/krikri/issues/2918
- Class: behaviour (tier 1: an author-written `{{ }}` never evaluates, so a
  module argument, fact or message keeps literal brace text)

**What diverged.** `raw_secret: !unsafe "{{ vault_token }}"` beside
`token: "{{ vault_token }}"`: ansible renders task 2 to `abc123`, while
krikri printed `{{ vault_token }}` for both. The match was on exact TEXT,
not ownership, so whichever variable spelled the tagged text was frozen.

**Why.** ansible-core taints the ONE object its `!unsafe` constructor built
and consults that object's tag at every later templating decision. krikri
recorded each `!unsafe` scalar's text in a process-global set, and every
re-render gate passed any value with that exact text through verbatim. The
registry now records the variable binding each tagged scalar was declared
under (the mapping keys on its path, plus the root an `include_vars: name:`
wrap puts it under) and only that binding keeps its text verbatim; hostile
execution-result text still has no author binding and stays text-keyed.
