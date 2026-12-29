# 3632 - Python float str() stays decimal for non-integral values in [1e15, 1e16)

- Issue: https://github.com/weirdbricks/krikri/issues/3632
- Class: task-param wire / float text formatting

## What diverged

A non-string float literal in [1e15, 1e16) was formatted with Crystal's
`Float64#to_s`, which switches to e-notation at 1e15:
`1234567890123456.7` became `1.2345678901234568e+15`. Python str()/repr()
stays in plain decimal until 1e16, so real Ansible writes
`1234567890123456.8` (verified against ansible-core 2.21.6).
