# #3118 - amazon.aws missing-botocore gate under a pinned interpreter

- Issue: https://github.com/weirdbricks/krikri/issues/3118
- Class: structured-output + error-text divergence in the amazon.aws
  family krikri implements (the AnsibleAWSModule boto3 gate)

**What diverged.** With valid arguments, the next thing real's
`AnsibleAWSModule` does is import boto3/botocore, and a target
interpreter without them fails every module with

```
Failed to import the required Python library (botocore and boto3) on <host>'s Python <interpreter>. Please read the module documentation and install it in the appropriate location. If the required library is installed, but Ansible is using the wrong Python interpreter, please consult the documentation on ansible_python_interpreter
```

built by `missing_required_lib` from `sys.executable` of the interpreter
the MODULE runs under. krikri's gate probed Ansible's interpreter
DISCOVERY instead of the task's `ansible_python_interpreter` pin, so a
task pinned at an interpreter without botocore ran past the gate in
krikri (its discovery python has botocore) and failed on credentials
where real failed at the gate.

**What this case pins.** The gate failure for two modules under the
pinned `./python-no-boto` interpreter, message and [ERROR] chain
byte-exact. The wrapper execs `/usr/bin/python3 -S`, whose `sys.executable`
is `/usr/bin/python3` on every Debian-family host - so the interpreter
path in the message is machine-independent, and the recording machine's
own hostname is normalized to `<HOST>` by the transcript layer.

**Fixture.** `python-no-boto` is the interpreter pin (same
case-relative addressing the `always-fail` stub transports use);
`collections/ansible_collections/amazon/aws` carries the pinned
amazon.aws 10.1.1 module files and module_utils closure the payload
build needs before the gate ever runs (see
`3118-aws-error-surface/NOTES.md` for the release pin's rationale).
