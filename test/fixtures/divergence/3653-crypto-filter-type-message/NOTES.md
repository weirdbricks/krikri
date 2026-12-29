# 3653 - community.crypto input type message drops the offending Python type

- Issue: https://github.com/weirdbricks/krikri/issues/3653
- Class: native filter error wording

## What diverged

An int passed to `community.crypto.split_pem` (and the other community.crypto
PEM filters) is refused with "The <fqcn> input must be a text type" in krikri,
while community.crypto 3.1.1's own Python appends `, not <class 'int'>`.
krikri's `crypto_filter_text` now includes the offending Python type name.
