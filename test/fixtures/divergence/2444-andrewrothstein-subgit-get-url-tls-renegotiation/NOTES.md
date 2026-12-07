- issue: #2444
- role: andrewrothstein.subgit (v1.0.11, from galaxy)
- round: round29944467 (logs___1796666191)
- phase: cold and warm (block 23)
- task: Downloading https://subgit.com/download/subgit-3.3.18.zip
- divergence: task results differ: ansible=[changed] krikri=[fatal]
- round versions: krikri 0.9.3552 (debug), ansible-playbook [core 2.21.6]

`get_url` fails in the TLS handshake against subgit.com while real ansible
downloads the zip. The host's Apache/mod_ssl (OpenSSL/1.0.2u) answers every
connection with a HelloRequest after the handshake, i.e. it asks the client for
a renegotiation. urllib's `ssl.create_default_context()` leaves that enabled and
the response arrives anyway; Crystal's `OpenSSL::SSL::Context::Client` sets
`SSL_OP_NO_RENEGOTIATION`, so krikri's TLS client answered the HelloRequest with
a fatal alert, tearing the connection down before a single response byte.

The round's krikri output named neither of those steps: the alert surfaced as
`SSL_shutdown: ... shutdown while in init` from the connection close, which
`HTTPDownload` ran in an `ensure` and so reported instead of the handshake
error. Fixing the context gives the same result real ansible gets; the close no
longer overrides a completed download either (module result unchanged either
way, since the failure is gone).

## Divergent block

```
ansible: changed: [testhost]
krikri:  [ERROR]: Task failed: Module failed: Request failed: <urlopen error SSL_shutdown: error:0A000197:SSL routines::shutdown while in init>
```

## Corpus fit

`expected.out` is a fresh capture of `playbook.yml` from real ansible-core
2.21.6. The play is the role's own `tasks/main.yml` download task with its
`vars/main.yml` values pinned inline, minus `become: true` / `become_user:
root` (the corpus replays unprivileged on the capture host), and with
`subgit_tmp_zip` pointed into the case's scratch directory instead of the
role's `/tmp`.

The 25MB archive really is downloaded: what diverges is the TLS layer of that
request, not its payload, so a stand-in file would not exercise it. Like the
other corpus cases that fetch from the internet (etcd, vim spell files, the
chromium archive) this one needs network access on the replay host, and it
covers the fix only while subgit.com keeps asking for the renegotiation.
