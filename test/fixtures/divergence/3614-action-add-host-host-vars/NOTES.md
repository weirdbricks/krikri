# #3614 - add_host leaked list markers and misclassified raw scalar input

- Issue: https://github.com/weirdbricks/krikri/issues/3614
- Class: action-plugin parameter decoding / error classification

**What diverged.**

- `add_host` host vars with a list containing non-string members
  (`lst: [a, 1, true]`, `nums: [1, 2]`, `flags: [true]`): krikri only decoded
  scalar member markers and leaked `\ue000nonmember:...` text into the host
  var and registered result. Real keeps native lists.
- `add_host: foo` (free-form scalar string): real raises `Task failed: Invalid
  raw parameters passed, requires a dictionary/mapping got a
  <class 'ansible.module_utils._internal._datatag._AnsibleTaggedStr'>`; krikri
  reported `name, host or hostname needs to be provided`.

**Fixture.** Minimal localhost add_host tasks; the registered results are shown
via `to_json` so the host_vars types and raw-failure registered msg are pinned.
