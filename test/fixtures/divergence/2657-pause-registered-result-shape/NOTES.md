# 2657 - a registered pause result's shape

- Issue: https://github.com/weirdbricks/krikri/issues/2657
- Playbook: `000127-pause-happy.yml` (krikri-playbook-generator, seed
  1794001604), persisted under the generator's own `playbooks/` directory.

## What diverged

krikri's `pause` decided the shape of its REGISTERED result from 2.19-era
observations, and 2.21.6 shapes it differently:

- the two derived keys are there after all. `PluginResult`'s
  `as_result_dict` splits `stdout`/`stderr` into `stdout_lines`/
  `stderr_lines` for EVERY result that carries them, pause included, so a
  registered pause ends `..., user_input, stdout_lines:
  ["Paused for N seconds"], stderr_lines: []`. krikri opted out of that
  derivation with an internal `_ansible_omit_command_lines` marker
  ("live-verified vs 2.19.11"), so both keys were missing - solo and per
  loop item.
- the non-interactive-stdin warning is carried on the RESULT as well as
  displayed. A prompt-only pause (no duration) makes real's
  `display.prompt_until` raise `AnsiblePromptNoninteractive`; the
  `[WARNING]:` line prints once per run (Display dedupes the text), but
  `utr.finalize_warnings` attaches it to that task's own result, so the
  registered dict carries `warnings: [...]` - after `failed`, before `rc`.
  krikri wrote the warning straight to stderr and never carried it.

The generated playbook registered the pause result but never printed it, so
the round only saw this once a play happened to display the register.

## What this case pins

The round's own task verbatim, plus `debug` tasks showing the parts of the
registered dict that are deterministic: the sorted key set (solo, with and
without the warning, and per loop item), `stdout_lines`/`stderr_lines`
membership, `echo`/`rc`, and the warning text. The per-run `start`/`stop`/
`delta`/`stdout` values are deliberately not printed - they are the wall
clock, and the corpus compares byte for byte.

`expected.out` is real ansible-playbook 2.21.6's transcript for this
playbook (`bin/krikri-capture-case`), never krikri's own output.
