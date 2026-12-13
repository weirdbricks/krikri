# #2579 - ansible.builtin.user: local create tail accumulates stdout

- Issue: https://github.com/weirdbricks/krikri/issues/2579

**What diverged.** `create_user_useradd`'s local branch runs `lchage -E`
and one `lgroupmod -M` after `luseradd`, doing `out += _out` for each,
and main() puts the accumulated text in the result. krikri attached only
the first command's output.

The libuser tools are stubs that echo their argv, so the case records the
exact command sequence without creating an account.
