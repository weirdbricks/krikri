# 3517 - key=value split copies disagreed on spaces and escaped quotes

- Issue: https://github.com/weirdbricks/krikri/issues/3517

## What diverged

Four copies of ansible's split_args/parse_kv/unquote had drifted (the
csvfile, sequence and password lookups, and the config list type). The
csvfile copy collapsed the double space in a search key to one space,
and it decoded `\=` before the equals test, which ansible does not do.
Its quote tracking also treated an escaped quote as opening a quote.
Real ansible-core 2.21.6 keeps the raw key's spacing and original text
(`_raw_params` is joined from the undecoded tokens), and it does not
open a quote at an escaped one.

## What this case pins

Two csvfile terms against a copied csv file: a key holding a double
space (found, `one`) and a key holding an escaped quote (not found,
`[]`, because the raw key keeps its backslash). The csv file is written
by a copy task in the playbook so the case has no extra input files.
Shared implementation: src/krikri/ansible_splitter.cr.
