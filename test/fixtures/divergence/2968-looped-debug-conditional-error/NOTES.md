https://github.com/weirdbricks/krikri/issues/2968

A failed looped `debug:` dumps each item as its msg alone and closes with the
`One or more items failed` fatal line (ansible's callback strips `results` off
debug results). The `[ERROR]` block of a raising conditional belongs before its
own item's line, and rescue: reads the loop aggregate as ansible_failed_result.
