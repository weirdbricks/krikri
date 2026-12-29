# 3618-native-msg-leaf-nested-braces

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: Nested braces in msg container leaf whole-span predicate

## What diverged

The container leaf whole-span check was quote-aware, but the inner structured evaluation used the non-quote-aware whole_span_exact? predicate, so expressions containing literal '{{' in a string fell back to repr text.

Real evaluates the whole-span expressions natively; krikri fell back to text.
