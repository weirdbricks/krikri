# #2725 - human_readable/human_to_bytes were not ports of ansible-core's formatters

- Issue: https://github.com/weirdbricks/krikri/issues/2725
- Confirmed against ansible-core 2.21.6 (localhost, local connection)

## What diverged

`human_to_bytes` only understood two-letter units (`KB`, `MB`), returned a
string instead of a Python `int`, ignored `default_unit`/`isbits`, truncated
instead of bank-rounding, and returned `0` for input real rejects.
`human_readable` printed the `Bytes` unit as an integer, multiplied the value
by 8 for `isbits=true` (real only swaps the suffix), ignored `unit=`,
truncated float input, and returned `0 Bytes` where real fails with
`human_readable() failed on bad input`.

## Case

One playbook covers task arguments, `map('human_to_bytes')`, `set_fact` and
the `.j2` template shape, with the expected failures ignored.

Deliberately not in this case: `'12X' | human_to_bytes` and
`'x' | human_readable`. Their top-level message and fatal line match after the
fix, but real also prints the wrapped ValueError in a second
`<<< caused by >>>` block (krikri flattens the chain into one message) - an
error-chain display difference, not a formatter behaviour, left unfixed.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2725-human-bytes-formatting`,
never from krikri's own output.
