# #3614 - -vvv failed no_log censored dumps are pretty-printed

- Issue: https://github.com/weirdbricks/krikri/issues/3614

The no_log failure branches hardcoded compact censored JSON instead of
using dump_suffix, so at -vvv real pretty-prints the censored fatal and
failed-item payloads while krikri kept one line.
