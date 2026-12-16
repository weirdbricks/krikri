# #2936 - an assert item that cannot compile still warned about its fact read

- Issue: https://github.com/weirdbricks/krikri/issues/2936
- Role: chriswayg.mailcow, its first task copied verbatim
- Class: output gap (extra `INJECT_FACTS_AS_VARS` deprecation block)

`ansible_memory_mb.real.total >= {{ mc_min_memory }}` is not a Jinja
expression, so real fails while compiling it and never reads the fact. krikri
only skipped its fact-read scan for an unknown filter or test name, so it
printed a deprecation block for a read that never happened.
