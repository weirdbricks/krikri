# vi7.docker: Install Docker CE packages

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #3234
- role: vi7.docker
- round dir: /home/labros/git_work/krikri-role-tester/logs___1798006152/vi7_docker
- phase: cold (block 6)
- task: Install Docker CE packages
- divergence: bytes differ (448 B ansible, 2324 B krikri)
- first differing line:

  ```
  ansible: [ERROR]: Task failed: Module failed: No package matching 'docker-ce-20.10.22' is available
  krikri:  [ERROR]: Task failed: Module failed: Depsolve Error occurred: 
  ```

- round versions: krikri 0.9.4067, ansible-playbook [core 2.21.6]
- live: package changes host state (needs a real host)

## Corpus fit

`expected.out` is the ansible side of that one block: what the round itself proves,
with `<WORK>` standing in for each engine's playbook directory in the round and the
round's `testhost` inventory alias rewritten to `localhost`. The banner lost
its `TASK [<role> : ...]` prefix.

This case cannot run in-process, so `live/cases.txt` carries its row for
a real-host round instead of a replay; `task.yml` is the task to run there.
The task body was lifted verbatim from `work/roles/vi7.docker/tasks/docker.yml:12`; its parameters are
verbatim, so any role variables they reference are not defined here.

## Divergent block

### ansible

```
TASK [Install Docker CE packages] **********************************************
[ERROR]: Task failed: Module failed: No package matching 'docker-ce-20.10.22' is available
Origin: <WORK>/roles/vi7.docker/tasks/docker.yml:12:3

10     creates: /etc/yum.repos.d/docker-ce.repo
11
12 - name: Install Docker CE packages
     ^ column 3

fatal: [localhost]: FAILED! => {"changed": false, "msg": "No package matching 'docker-ce-20.10.22' is available"}

```

### krikri

```
TASK [Install Docker CE packages] **********************************************
[ERROR]: Task failed: Module failed: Depsolve Error occurred: 
Problem repository: [_dnf_local]
bandwidth: 0
baseurl: file:///var/lib/dnf/plugins/local
cachedir: /var/cache/dnf
cost: 500
countme: 0
deltarpm: 1
deltarpm_percentage: 75
enabled: 1
enabled_metadata:
enablegroups: 1
exclude:
excludepkgs:
fastestmirror: 0
gpgcheck: 1
gpgkey:
includepkgs:
ip_resolve: whatever
max_downloads_per_mirror: 3
max_parallel_downloads: 3
mediaid:
metadata_expire: 172800
metalink:
minrate: 1000
mirrorlist:
module_hotfixes: 0
name: _dnf_local
password:
priority: 99
protected_packages: dnf, dnf, yum
proxy:
proxy_auth_method: any
proxy_password:
proxy_sslcacert:
proxy_sslclientcert:
proxy_sslclientkey:
proxy_sslverify: 1
proxy_username:
repo_gpgcheck: 0
retries: 10
skip_if_unavailable: 1
sslcacert:
sslclientcert:
sslclientkey:
sslverify: 1
sslverifystatus: 0
throttle: 0
timeout: 30
type:
user_agent: libdnf (Ubuntu 24.04; generic; Linux.x86_64)
username:
/bin/bash: line 1: yum: command not found
Origin: <WORK>/roles/vi7.docker/tasks/docker.yml:12:3

10     creates: /etc/yum.repos.d/docker-ce.repo
11
12 - name: Install Docker CE packages
     ^ column 3

fatal: [localhost]: FAILED! => {"changed": false, "msg": "Depsolve Error occurred: \nProblem repository: [_dnf_local]\nbandwidth: 0\nbaseurl: file:///var/lib/dnf/plugins/local\ncachedir: /var/cache/dnf\ncost: 500\ncountme: 0\ndeltarpm: 1\ndeltarpm_percentage: 75\nenabled: 1\nenabled_metadata:\nenablegroups: 1\nexclude:\nexcludepkgs:\nfastestmirror: 0\ngpgcheck: 1\ngpgkey:\nincludepkgs:\nip_resolve: whatever\nmax_downloads_per_mirror: 3\nmax_parallel_downloads: 3\nmediaid:\nmetadata_expire: 172800\nmetalink:\nminrate: 1000\nmirrorlist:\nmodule_hotfixes: 0\nname: _dnf_local\npassword:\npriority: 99\nprotected_packages: dnf, dnf, yum\nproxy:\nproxy_auth_method: any\nproxy_password:\nproxy_sslcacert:\nproxy_sslclientcert:\nproxy_sslclientkey:\nproxy_sslverify: 1\nproxy_username:\nrepo_gpgcheck: 0\nretries: 10\nskip_if_unavailable: 1\nsslcacert:\nsslclientcert:\nsslclientkey:\nsslverify: 1\nsslverifystatus: 0\nthrottle: 0\ntimeout: 30\ntype:\nuser_agent: libdnf (Ubuntu 24.04; generic; Linux.x86_64)\nusername:\n/bin/bash: line 1: yum: command not found", "rc": 127, "results": []}

```
