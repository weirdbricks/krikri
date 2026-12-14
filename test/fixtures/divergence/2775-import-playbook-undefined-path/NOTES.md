# #2775 - import_playbook refuses an undefined path template

- Issue: https://github.com/weirdbricks/krikri/issues/2775

**What diverged.** real's Templar refuses an undefined name in the
`import_playbook:` value at post_validate, before any file is opened:
`[ERROR]: Error processing keyword 'import_playbook': 'undef_path' is
undefined` with the value's own Origin (column 20, the opening quote),
parser-error rc=4. krikri treated the literal `{{ undef_path }}` as a
file name and reported it missing (rc=1).

**Fixture.** One entry whose path is a template naming an undefined
variable. `expected.out` and `exit_code.txt` (rc=4) are real
ansible-core 2.21.6.
