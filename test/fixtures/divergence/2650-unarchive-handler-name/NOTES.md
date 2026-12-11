# #2650 - unarchive: the result's `handler` names the class real's pick_handler picked, and `files` carries its filters

- Issue: https://github.com/weirdbricks/krikri/issues/2650
- Playbook: `krikri-playbook-generator` case `000003-multi-unarchive-chaos`
  (the row `kpg___1794278497`/`cea0c9d5e5c8` that filed the issue)
- Class: result-shape gap (two keys of the registered result)

## What diverged

The issue was filed from two kpg rows, neither of which is a live unarchive
divergence on current `main` (see the issue's closing comment): the older one
(`kpg___1794051274`) was the non-string `src:` crash fixed as #940, and this
one's diff lines were the *template* task's copy `checksum`s, fixed as #1072 -
`triage_group` even records the same signature as `kpg:template`. Reviewing
the module turned up these two real gaps instead, both visible the moment a
registered result is printed (`debug: var=`, `-v`, or a failure's
`fail_json(**res_args)`):

```
 handler=TarArchive            handler=TgzArchive
 files=['a.txt', 'sub/b.txt']   files=['a.txt', 'sub/b.txt', 'skip.txt']
```

- `handler` - real's `pick_handler` returns the winning CLASS from
  `[ZipArchive, ZipZArchive, TgzArchive, TarArchive, TarBzipArchive,
  TarXzArchive, TarZstdArchive]`, so an uncompressed `.tar` reports
  `TarArchive` (its own probe carries no compression flag). krikri collapsed
  the whole tar family into one handler and always reported `TgzArchive`.
- `files` - real's `res_args['files']` IS `handler.files_in_archive`, the same
  list its attribute pass walks, so a `list_files: true` task's `exclude:`
  (and `include:`, and a `--strip-components` `extra_opts:`) filters it.
  krikri listed the raw archive, reporting members it had just excluded from
  extraction.

## What this case pins

The row's `Unarchive #3.0` task shape (plain `.tar`, the podman image's own
`/opt/kpg-fixtures/archive.tar` replaced by a three-member archive checked in
as `archive.b64`), with `list_files: true` and `exclude: [skip.txt]` added so
both keys are in the transcript, plus a `debug:` that prints them (with the
extraction command, which names the staged copy) rather than the whole result
- `add_path_info`'s stat block would otherwise pin the replay account's
uid/gid.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6. Both keys were verified live (podman, poison-free A/B)
before and after the fix; `TgzArchive`/`ZipArchive` remain correct for a
gzip-compressed archive and a zip.
