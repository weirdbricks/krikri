# #2748 - the ini lookup parses with configparser and passes its options through

- Issue: https://github.com/weirdbricks/krikri/issues/2748

**What diverged.** ansible.builtin.ini (`plugins/lookup/ini.py`) parses the
whole file with Python's `configparser.ConfigParser`, then reads one option
per term. krikri used a line scanner that accepted `key=value` before any
`[section]` header, never failed a missing section, read only the first term,
matched option names case-sensitively, and ignored `default`, `type`, `re`,
`allow_no_value` and `encoding`. Real's behaviours the scanner missed:

- a file whose first non-comment line has no section header fails with
  configparser's `MissingSectionHeaderError` text (the offending line quoted,
  source `<???>` because the plugin reads from a StringIO);
- option names are lowercased (`optionxform`) unless `case_sensitive` is a
  KWARG - an inline `case_sensitive=` does not reach the parser, which real
  builds once before the term loop;
- a missing section fails with `No section 's' in 'file'.`, while a missing
  option answers `default=` (the empty string by default);
- `re=true` returns every value whose option name matches the key as a regex
  (DEFAULT keys first, then the section's);
- `type=properties` prepends a `[java_properties]` header and reads that
  section;
- `allow_no_value` accepts a line with no delimiter (its value is `None`, so
  it contributes nothing) and rejects such a line without the option;
- every term contributes one value, joined by the caller.

**Fixture.** `valid.ini` pins basic/default/case/re/multi-term/encoding;
`nv.ini` pins `allow_no_value`; `props.properties` pins `type=properties`;
`d.ini` is the issue's file with `k1=one` before any section, so the last
task fails with configparser's no-section-headers error after every earlier
task printed.

**Note on the issue's `type=integer`.** Installed ansible-core 2.21.6 declares
`type` with `choices: ['ini', 'properties']` only and fails
`type=integer` with `Invalid value 'integer' for config 'type' for 'ini'
lookup plugin.`; it does not coerce to an integer. The fixture pins the
verified 2.21.6 behaviour, including the chained form of that rejection:
the task's `msg` carries only the first sentence while the innermost
`<<< caused by >>>` stanza adds `Valid values are: ini, properties`.

**Capture note.** `PYTHONWARNINGS=ignore` for the box's
`CryptographyDeprecationWarning`, as in the other Python-starting cases.
Everything else is real ansible-core 2.21.6's own transcript.
