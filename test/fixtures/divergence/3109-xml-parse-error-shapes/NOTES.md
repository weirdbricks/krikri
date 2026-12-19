# 3109 - community.general.xml: XMLSyntaxError wording and source labels

- Issue: https://github.com/weirdbricks/krikri/issues/3109
- Class: tier 1 behavioural (failure text of a rejected document)

## What diverged

A malformed document fails with "Error while parsing document: <source>
(<lxml error>)" where <lxml error> is lxml's XMLSyntaxError str - the
libxml2 wording plus `, line L, column C (<basename>|<string>, line L)`.
krikri's parser reported the same conditions in its own words, the
xmlstring source label printed the whole CONTENT where real prints the
literal `xml_string`, and an empty-string `xmlstring:` with no `path:`
fell into real's `os.path.isfile(None)` TypeError ("stat: path should be
string, bytes, os.PathLike or integer, not NoneType").

## Why

`plugins/xml.cr`'s parse_doc now translates the shard parser's conditions
into libxml2's wordings (mismatched-end-tag/premature-end derive the
named tag's own start line like libxml2 reports it) and carries the
document name real names; the source gate follows real's TRUTHINESS
(`if xml_string: ... elif os.path.isfile(xml_file)`), so an empty
xmlstring is absent and a missing path raises the stat TypeError.

## Fixture

`m1.xml`-`m4.xml` are the case's own malformed scratch documents.
`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6 + community.general 12.5.0.
