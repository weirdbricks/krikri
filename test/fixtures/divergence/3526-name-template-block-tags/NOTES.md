# 3526 - a name carrying block tags

- Issue: https://github.com/weirdbricks/krikri/issues/3526
- Class: output text - warning/banner differ from real ansible

## What real does (ansible-core 2.21.6)

A block-tagged name is one template: a compile failure (`{% if a b %}`) replaces the whole name with one "Syntax error in template:" marker; an undefined condition splices its error plus "template potentially truncated" after the preceding literal text; a well-formed if renders its branch inline.

## What krikri did

Block-tagged names took the lenient whole-name substitution, which rescued every failure back to the raw name text - no warning, no markers, and no branch rendering for a plain `{% if %}`.

## Fixture

`expected.out` is `bin/krikri-capture-case`'s capture from real ansible-core 2.21.6 (PYTHONWARNINGS=ignore).
