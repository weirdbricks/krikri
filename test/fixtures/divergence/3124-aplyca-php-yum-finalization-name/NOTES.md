# 3124 - Aplyca.PHP's yum task fails task-args finalization on undefined
# `php.package`. ansible-core 2.21.6 resolves `yum:` through the builtin
# runtime's ACTION routing redirect (yum -> ansible.builtin.dnf), so the
# error chain names `ansible.builtin.dnf`; krikri's finalization error only
# followed the modules routing table and named `ansible.builtin.yum`.
# Issue: https://github.com/weirdbricks/krikri/issues/3124
