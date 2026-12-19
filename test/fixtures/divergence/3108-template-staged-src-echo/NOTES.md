# 3108 - a template's registered result echoes the staged `.source<ext>` path

- Issue: https://github.com/weirdbricks/krikri/issues/3108
- Source: kpg batch 3108-a (signatures 4e3b4f948962/406f6d066ebe), `template` module
- Class: tier-1 structured output (registered result surface)

Real's template action hands the rendered content to the copy ACTION,
which stages it on the target as
`<remote_tmp>/ansible-tmp-<epoch.micro>-<pid>-<random>/.source` with the
dest's extension appended (`os.path.splitext(dest)[1]`: none for
`destnoext`, `.conf` for `dest.conf`, `.hidden` for `kpg3108-.hidden`)
and runs the copy MODULE with src=that; the module's result - and so the
registered `src` - echoes the staged path. krikri echoed its controller-
side rendered-source path (`~/.ansible/tmp/ansible-local-<rnd>/tmp<rnd>/
rich.j2`) instead. The diff's `after_header` IS the controller-side
staged path on both engines (unchanged); only the result's `src` is the
remote stage. `BasePlugin#staged_src_echo` (moved from CopyPlugin) now
builds the echo for the write path too (issue #3108, live-verified vs
2.21.6 through a registered result). The idempotent/unchanged result and
the `force: false` no-op keep their own shapes (no `src` / the local
staged path) - also live-verified.
