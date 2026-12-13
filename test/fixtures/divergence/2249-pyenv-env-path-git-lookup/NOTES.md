# lfit.python-install: the pyenv block's `environment:` PATH and its deprecation

- issue: #2249
- role: lfit.python-install (ubuntu)
- round: round29937522 (krikri 0.9.3404, commit 5cf343cad8ec)
- phase: cold and warm (blocks 8 and 9)
- task: `Install pyenv v2.4.13` inside the role's
  `Install Python 3.x versions via pyenv` block
- divergence: two separate gaps, both about the block-level
  `environment:` keyword:

  1. The task fails on both engines because the round's host had no git
     installed, but the failure quotes a different PATH:

     ```
     ansible: ... in paths: /opt/pyenv/bin:/usr/local/sbin:/usr/local/bin:...
     krikri:  ... in paths: /usr/local/sbin:/usr/local/bin:...
     ```

     The task's `environment: PATH: '/opt/pyenv/bin:{{ ansible_env.PATH }}'`
     reaches the module process in both engines, but ansible's
     `get_bin_path` reads the MODULE process's `os.environ` (the keyword has
     already replaced it), while krikri's git plugin searched the plugin
     process's own PATH, which the keyword never touches.
  2. ansible prints the INJECT_FACTS_AS_VARS deprecation block for the
     block-level `PATH:` entry (Origin at the entry's value token); krikri
     printed blocks for the task-level `when:`/`with_first_found` reads but
     none for an entry inherited from a block, so the whole block was lost
     after the PLAY RECAP.

- round versions: krikri 0.9.3404, ansible-playbook [core 2.21.6]

## Corpus fit

`expected.out` is a fresh capture of `playbook.yml` from real ansible-core
2.21.6 over this directory. `<WORK>` stands in for the case's scratch
directory.

Adaptations, all of them about running the role's task on localhost:

- the block runs under `become: true` in the role; it is dropped here (a
  localhost capture cannot sudo, and the git probe fails before any
  privileged work - the same adaptation 1583 and 1643 use).
- `env.txt` pins `PATH` to a directory that does not exist, so no git binary
  is found anywhere - exactly the state the round's host was in. This is what
  the first divergence is about: `get_bin_path`'s failure quotes the
  directories it searched, so the captured PATH must not be the developer's
  own. A PATH with no `/usr/bin` would also break the local connection's own
  temp-dir helper, so `env.txt` enables pipelining, which is what lets both
  engines run the module from a PATH that contains nothing.
- `inventory.ini` pins the interpreter on the `[local]` host, the only
  spelling both engines read alike.

The task body is the role's `tasks/main.yml:42` verbatim
(`roles/lfit.python-install/` holds the round's role tree).

Capture it with:

    bin/krikri-capture-case test/fixtures/divergence/2249-pyenv-env-path-git-lookup
