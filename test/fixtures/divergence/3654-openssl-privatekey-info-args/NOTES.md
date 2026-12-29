# 3654 - openssl_privatekey_info ignores positional args and option type checks

- Issue: https://github.com/weirdbricks/krikri/issues/3654
- Class: collection filter option binding and type validation

## What diverged

`community.crypto.openssl_privatekey_info` is a plain Python filter
`openssl_privatekey_info_filter(data, passphrase=None,
return_private_key_data=False)`. Real community.crypto 3.1.1 binds extra
positional arguments to `passphrase` then `return_private_key_data`, rejects
unexpected or duplicate arguments with Python's own binding TypeErrors, and
checks the option types before opening the key:

- `passphrase=1` fails with `The passphrase option must be a text type, not <class 'int'>`
- `return_private_key_data='yes'` fails with `The return_private_key_data option must be a boolean, not <class 'str'>`

krikri read only the two keyword arguments, coerced a non-text passphrase to
nil and any non-true return flag to false, so both tasks failed later with the
PEM load error instead (and positional options were dropped entirely).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 with community.crypto 3.1.1.
