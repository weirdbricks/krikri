# 3618-native-find-templated-json-string

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: Whole-span template yielding a JSON-looking string for find paths

## What diverged

find's legacy parser decoded unmarked bracket text as a JSON list, and the whole-span wire did not mark JSON-looking string results, so a template rendering the string '["/tmp"]' was treated as a list path instead of one literal path string.

Real treats the rendered string as a Python str (check_type_list comma-splits it) and warns the path is not a directory; krikri treated the text as a JSON list and searched /tmp.
