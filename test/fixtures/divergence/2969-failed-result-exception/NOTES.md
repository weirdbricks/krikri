https://github.com/weirdbricks/krikri/issues/2969

rescue:'s `ansible_failed_result` is the same exported result register: gets:
`exception: "(traceback unavailable)"` and `changed` on a failed result (and
on each failed loop item), no private `_ansible_*` keys. krikri bound the raw
internal result, and nothing at all after a failed include_vars:.
