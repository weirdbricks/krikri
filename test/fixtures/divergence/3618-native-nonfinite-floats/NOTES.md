# 3618-native-nonfinite-floats

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: Non-finite whole-span floats

## What diverged

native_text_render? did not recognize inf/nan renders and the whole-span native wire parsed the payload with plain JSON.parse instead of decode_native_wire_json, so non-finite float results became string text.

Real keeps float Infinity/-Infinity and fails int conversion with 'cannot convert float infinity to integer'; krikri saw string 'inf'.
