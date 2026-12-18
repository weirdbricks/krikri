# #3050 - thulium_drake.ansible_semaphore: apt deb: file:// URL not fetched

- Issue: https://github.com/weirdbricks/krikri/issues/3050
- Role: `thulium_drake.ansible_semaphore` (ubuntu), round `logs___1797628036`
- Class: behavioural bug (task failed where ansible installed the package)

**What diverged.** The role downloads Semaphore to `/tmp/semaphore.deb`
and installs it with `apt: {deb: "file:///tmp/semaphore.deb"}`. Real
ansible's apt main() fetches any `deb:` containing `://` through
`fetch_file`, whose urllib FileHandler copies the local file and hands
python-apt the copied path, so the package installs. krikri only fetched
`http://` / `https://` sources and passed `file:///tmp/semaphore.deb`
literally to the install, failing with
`Unable to install package: E:Could not open file file:///tmp/semaphore.deb`.

**Why.** `PluginHelpers::HTTPDownload` now owns the `file://` fetch (copied
from get_url's earlier private implementation) so every fetch_url-shaped
consumer - apt/package `deb:` installs, get_url and deb822_repository -
shares urllib's local-file copy and error wording. `handle_deb` routes
`file://` sources through it like HTTP URLs, including fetch_file's
"Failure downloading <url>, Request failed: <urlopen error ...>" failure.

**Fixture.** The role's failing task with a minimal `.deb` built in the
scratch tree (the role's GitHub download is replaced by the file URL) and
`bin/dpkg`/`bin/dpkg-query` doubles so nothing mutates the host.
`expected.out` was captured with `bin/krikri-capture-case` from
ansible-core 2.21.6.
