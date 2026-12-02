# 2220 - a multi-line task name lost its template-error Origin

- Issue: https://github.com/weirdbricks/krikri/issues/2220
- Role: `RedHatOfficial.rhel7_cis` (ubuntu), round round29936792, krikri 0.9.3377.

## What diverged

Many of the role's task names reference the `pam_file_path` local fact that
its own `set_fact` never set (the remediation block was skipped), so each one
banners a `<< error 1 - 'pam_file_path' is undefined >>` marker. Real ansible
prints one `[WARNING]: Encountered 1 template error.` block per task, each
Origins at the task's own `- name:` line - the opening quote of the value, or
the value's first character for a plain scalar.

krikri printed an ORIGIN-LESS block instead for every name written across two
physical lines (and, since identical blocks dedup, only one of them):

    [WARNING]: Encountered 1 template error.
    error 1 - 'pam_file_path' is undefined
    (blank)

YAML folds such a name into one space-joined value, and the locator that finds
the task's `- name:` line compared only the raw text of that one line, so it
never matched and the Origin came out nil. The check-phase transcript lost
29 of the role's 65 warning Origins (27288 B ansible, 16120 B krikri).

## Case

The role's three "Limit Password Reuse: password-auth" tasks, copied verbatim
apart from `when: false`, which pins the skip the role reached on its own (its
`when:` named the skipped block's registered vars). Two of the names are the
folded ones; the third is single-line and matched all along, so the case pins
both shapes in one transcript.
