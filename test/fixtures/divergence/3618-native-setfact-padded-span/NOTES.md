# 3618-native-setfact-padded-span

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: Padded whole-span set_fact container leaf

## What diverged

rewrite_native_json_leaves stripped whitespace before the whole-span check, so a padded string leaf like " {{ n }} " was natively typed as int instead of kept as the string " 5 ".

Real keeps the padded leaf as the string " 5 "; krikri turned it into int 5.
