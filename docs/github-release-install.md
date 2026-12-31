# `github_release_install`

`github_release_install` - installs a binary from a GitHub release in one
idempotent task, collapsing the common 4-task `get_url` + `file` + `unarchive`
+ `file` (symlink) dance into a single task. ansible-core and
community.general have no "install a release asset" module -
`community.general.github_release` only *resolves* a release/asset URL, it
does not download, unpack or install - so a playbook using this module does
not run under `ansible-playbook`. Both `github_release_install:` and
`krikri.github_release_install:` spellings resolve;
`ansible.builtin.github_release_install` is deliberately NOT accepted (no
such Ansible module exists, and pretending otherwise would hide the
playbook's real `ansible-playbook` failure).

## Example

The gh CLI case that motivates the module - 4 tasks become 1:

```yaml
- name: Install gh cli
  become: true
  krikri.github_release_install:
    repo: cli/cli                     # required: owner/name
    symlink: /usr/local/bin/gh        # required: managed symlink -> /opt/gh/<tag>/gh
    asset: "gh_*_linux_amd64.tar.gz"  # required: wildcard, must match exactly one asset
    tag: "{{ gh_version }}"           # optional: omit = resolve latest
    install_dir: /opt/gh              # optional: default /opt/<symlink basename>
    checksum: "sha256:{{ gh_sha256 }}"  # optional: <algo>:<hex|url>, like get_url
    binary: gh_{{ gh_version }}_linux_amd64/bin/gh  # optional: archive member; defaults to symlink basename
    github_token: "{{ gh_token }}"    # optional: Bearer for API calls (public repos only in v1)
    prerelease: false                 # optional: affects latest resolution only
    timeout: 120                      # optional: asset-download read timeout (s); API calls use a fixed 10s
```

## Parameters

| param         | type              | default                    | notes |
|---------------|-------------------|----------------------------|-------|
| `repo`        | str, required     | -                          | `owner/name` |
| `symlink`     | path, required    | -                          | the managed symlink (see Layout below) |
| `install_dir` | path              | `/opt/<symlink basename>`   | versioned install root; the real binary lives at `<install_dir>/<tag>/<name>`. Defaults from the symlink name, not the asset name (which embeds the version and would break the versioned layout on upgrades) |
| `tag`         | str               | latest                     | pinned tag, or omit/`latest` to resolve via `/releases/latest`. The API's `tag_name` is the canonical tag and names the directory and record; a `v?\d...` spelling that 404s is retried once with the opposite `v` spelling |
| `asset`       | str, required     | -                          | wildcard pattern (`*`, `?`). Must match **exactly one** asset: 0 or >1 matches fail with the candidate list. An OS/arch auto-detect default is out of scope |
| `binary`      | str               | symlink basename           | path of the member to install **inside the archive** (e.g. `gh_2.40.0_linux_amd64/bin/gh`). Leading `./` is normalized; only the basename is written. Ignored for a raw-binary asset |
| `checksum`    | str               | -                          | optional. `<algo>:<hex>` or `<algo>:<url>` - the same grammar and algorithm set as `get_url`. Verifies the **downloaded asset bytes**; recommended for pinned tags, skippable when upstream integrity is trusted |
| `github_token`| str               | -                          | sent as `Authorization: Bearer` to API GETs, stripped on redirects. No env fallback (supply via Jinja/vault only). v1 scope: **public repos only** - the token lifts the API rate limit |
| `prerelease`  | bool              | false                      | affects **latest resolution only**: `/releases/latest` cannot return prereleases, so `prerelease: true` switches to the release list and takes the newest non-draft release with at least one asset, prereleases allowed (fails if the page holds none). A tag-pinned lookup that returns a draft is rejected; drafts are never installed |
| `state`       | present/absent    | present                    | `absent` removes the symlink and every module-owned versioned dir (see below) |
| `mode/owner/group` | str           | -                          | applied to the **real binary** and created directories, not the symlink. Default `0755` on the binary |
| `timeout`     | int               | 120                        | asset-download read timeout in seconds; must be a positive integer. GitHub API calls use the helper's fixed 10s timeout |

## Layout

- The real binary is installed at `<install_dir>/<canonical-tag>/<name>`:
  a raw-binary asset lands at `<install_dir>/<tag>/<symlink basename>`, an
  archive at `<install_dir>/<tag>/<basename of the selected member>`.
- `symlink` is **always a symlink** to the real binary - never a real file.
  If a regular file exists there, the module fails with a message telling
  you to remove it (no silent clobber). An existing symlink is replaced via
  temp-symlink + rename: one pointing at an older versioned dir is silently
  repointed (that is the upgrade path), and so is one pointing somewhere
  unrelated - only a real file at the path is an error.
- `install_dir`, `<install_dir>/<tag>` and the symlink's parent are created
  as needed; the `mode`/`owner`/`group` params apply to the created
  directories too.

## `state: absent`

Total removal, and no network: `tag` is **ignored**. `<install_dir>/*/` is
scanned for this module's record files (records carry the owning symlink +
install root) and **all** matching tag dirs are removed - old-version dirs
left behind by upgrades are cleaned too, whether or not the symlink still
resolves - along with the symlink itself. A regular file at the symlink path
is never touched. A second absent run is `ok`.

## Idempotency

A small schema-versioned JSON record is written atomically inside
`<install_dir>/<tag>/` (not next to the symlink) and removed on
`state: absent`. It carries the canonical tag, `repo`, owning `symlink`,
install root, asset name, asset URL, checksum and the effective `binary`
member (or `null`). The record is honored only if the `symlink` link still
resolves to the recorded real path; a dangling link invalidates it. All
recorded fields are compared, so changing any of them in the play
invalidates a tag-matching record. The fast path - a **pinned** tag whose
spelling maps to the recorded canonical tag, record matching and the
symlink resolving - skips the network entirely; file attributes are still
reconciled, so attribute drift on the binary reports `changed: true`. When
`tag` is omitted/`latest`, the module always hits the API and compares the
resolved tag against the record.

## Check mode

API reads happen (a 404/403 fails in check mode exactly like a real run);
nothing is downloaded, unpacked, symlinked or recorded. The task reports
`changed: true` without checksum verification. `state: absent` is
local-only and does no network at all. With `--diff`, the tag before/after
is shown (an unset/absent tag shows as `-`); binaries are never content-
diffed.

## GitHub API and rate limits

The release resolution calls (`/releases/latest`, `/releases/tags/{tag}`,
`/releases?per_page=100` for prerelease mode) each count against GitHub's
60-requests/hour unauthenticated per-IP limit - shared CI runners exhaust
it fast. Asset downloads via `browser_download_url` do **not** count
against it (they 302 to `objects.githubusercontent.com`, and the
`Authorization` header is stripped on that hop). A 404 fails with a message
naming repo + tag; 403/429 failures surface the rate-limit fields
(`x-ratelimit-remaining`, `retry-after`). `github_token` lifts the limit;
private-repo asset fetch is out of scope for v1.

## Attribution

The asset-selection heuristics (wildcard `*`/`?` semantics) and the
release-resolution logic (the `v`-prefix retry) are ported from
[devmatteini/dra](https://github.com/devmatteini/dra) (MIT, Copyright (c)
2021 - present Cosimo Matteini) as a Rust-to-Crystal translation; dra's
first-match ordering is deliberately not used - the wildcard must match
exactly one asset. Checksum verification, the idempotency record, the
install/symlink/absent flow, check mode and diff output are krikri's own.
dra's full license text is in [NOTICE](../NOTICE).