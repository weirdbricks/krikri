# #2877 - invalid connection-setting values fail like real

- Issue: https://github.com/weirdbricks/krikri/issues/2877
- Confirmed against ansible-core 2.21.6

## What diverged

Real validates connection settings when it resolves them instead of ignoring
a value it cannot use:

- `ansible_port`/`ansible_ssh_port` and `ansible_timeout`/`ansible_ssh_timeout`
  are int PlayContext fields converted by Base._get_validated_value, so
  `abc` fails the task with
  `Task failed: Error processing keyword 'port': The value 'abc' could not be converted to 'int'.`
  (and the same for 'timeout'), with the chain's lower links Origin'd at the
  variable's definition.
- `ansible_ssh_transfer_method` is the ssh plugin's `choices`, so a value
  outside sftp/scp/piped/smart fails with
  `Task failed: Invalid value 'weird' for config 'ssh_transfer_method' for 'ssh' connection plugin.`
  plus a caused-by segment carrying `Valid values are: ...`.
- `ansible_become_method` is loaded as a become plugin whenever become is
  enabled, so `nosuch` fails with

      Task failed: Invalid become method specified, could not find matching
      plugin: 'nosuch'. Use `ansible-doc -t become -l` to list available
      plugins.

krikri ignored all four and ran (or connected) anyway.

## Case

One localhost play with an invalid port, timeout and become method
(ignore_errors keeps the play going), then an ssh host with an invalid
transfer method whose `ansible_ssh_executable` is the `fakessh` stub.
`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2877-invalid-connection-settings`.
