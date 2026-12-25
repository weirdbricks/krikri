# 3529 — bigint sentinel still misread as str

Issue: https://github.com/weirdbricks/krikri/issues/3529

A YAML integer wider than Int64 (`999999999999999999999999`) is stored as a
`Krikri::BIGINT_SENTINEL_PREFIX`-marked string. Real ansible-core 2.21.6
holds it as an `_AnsibleTaggedInt` Python int, so arithmetic, `default`'s
boolean-argument validation, the `together` lookup, `split`'s separator
gate, and `sort(attribute=...)`'s per-item attribute miss all name that
class (or promote exactly / through float), never `str`, sentinel bytes, or
`KrikriJinja::BigIntValue`.

The playbook above covers the success arithmetic shapes in one transcript;
the failure shapes (`big + 'x'`, `big - 'x'`, `big * 'x'`, `'x' * big`,
`big / 'x'`, `missing | default('x', big)`, `lookup('together', big)`,
`'a,b' | split(big)`, `[1, 2] | sort(attribute=big)`) each abort the play, so
they are pinned by unit tests against the same real-ansible wording
(live-verified vs ansible-core 2.21.6) rather than in this one transcript:
a failing task ends the play and cannot share it.
