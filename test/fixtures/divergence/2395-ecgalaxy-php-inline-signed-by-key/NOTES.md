# #2395 - ecgalaxy.php: an apt diagnostic spanning lines lost everything after its first

- Issue: https://github.com/weirdbricks/krikri/issues/2395
- Role: ecgalaxy.php 2.0.0 (ubuntu), round round29942275
- Class: output gap - the failing task's msg, its `[ERROR]` block and its
  `fatal:` line carried the first line of apt's exception text only, where real
  ansible reports the whole text

**What diverged.** The role's rescue task (`package: name=[software-properties-common]`,
`tasks/setup-Debian.yml:20`) failed on a host whose apt source list its own
earlier `apt_repository` loop had left broken: the PPA's `Signed-By` is an
INLINE armored key and another entry for the same source carried a different
value, so apt refuses the list. Real ansible's msg quoted the entire exception
text, including the key block's own lines and apt's trailing
`, E:The list of sources could not be read.`:

```
[ERROR]: Task failed: Module failed: E:Conflicting values set for option Signed-By regarding source ... noble: -----BEGIN PGP PUBLIC KEY BLOCK-----

mQINBGYo0vEBEAC0Semxy5I2b8exRUxJfTKkHR4f5uyS0dTd9vYgMI5T3gsa7ypH
...
-----END PGP PUBLIC KEY BLOCK-----
 != , E:The list of sources could not be read.
```

while krikri stopped at `-----BEGIN PGP PUBLIC KEY BLOCK-----` (3982 bytes of
transcript against 645). The same truncation hit the role's `Enable APT
repositories` task and its check-phase `Install APT requirements` task.

**Why krikri had it wrong.** `AptLockRetry#apt_python_apt_import_crash` turned
krikri's own cache-open probe (`python3 -c 'import apt; apt.Cache()'`) into the
task msg by taking the traceback's exception-summary line as the whole text:
`apt_pkg.Error: <str>`. python (3.11+) prints a multi-line exception text's
remaining lines raw, so the summary line is only its first line - the reader
dropped every line after it.

**Fix.** The reader now keeps the summary line AND the lines under it, stopping
only at a fresh exception-summary line (which is where a following, separate
failure's text starts - issue #2163's missing-bindings line must still not be
folded into the msg).

**Fixture.** The role's failing task is copied verbatim (its `become: true`
dropped: the scratch host is not root, and the cache open that fails needs no
lock). The conflicting entries are committed as `sources.list.d/inline.sources`
(an inline armored key, its continuation lines indented - deb822's rule) and
`sources.list.d/path.sources`; because `APT_CONFIG`'s `Dir::Etc::sourcelist`
needs an absolute path, a first task writes that config into the case's scratch
copy and the package task hands it to both engines through its own
`environment:` - the machine's `/etc/apt` is never touched. `expected.out` was
captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.

The round's cold phase (pecl's own download-progress dots and pear's random
`pear-build-root*` temp directory) is third-party nondeterminism, not a krikri
divergence.
