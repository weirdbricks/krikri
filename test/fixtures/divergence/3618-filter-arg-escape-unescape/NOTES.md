# 3618-filter-arg-escape-unescape

Issue: https://github.com/weirdbricks/krikri/issues/3618

Class: Regex argument escape decoding

What diverged: JSON-encoded filter arguments reaching the hand-rolled regex path left \b/\uXXXX escapes undecoded, turning backspace into a word boundary and failing unicode patterns with PCRE2 escape errors.
