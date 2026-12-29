# #3614 - loop-source plugin failures keep their chained cause records

- Issue: https://github.com/weirdbricks/krikri/issues/3614
- Task: a filter/test plugin failing while resolving a loop: source must
  print the full wrapper as the `[ERROR]:` head, then the wrapper without
  detail at the loop value Origin and `<<< caused by >>>` cause record when
  one exists (hash, items2dict, comment), while a directly-raised plugin
  failure (b64decode) keeps only the head and Origin.

**What diverged.** resolve_loop_items_or_raise discarded the FilterPluginError
cause record when building LoopLookupError, and emit_loop_source_error_block
had no chained-cause rendering branch for loop-source plugin failures.
