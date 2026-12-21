# daixijun.php: Install dependencies

Extracted by `krikri-role-tester extract-repro` from one divergent round of the
real-host differential run, so the repro replays as a test instead of living in a
closed issue.

- issue: #3161
- role: daixijun.php
- round dir: /home/labros/git_work/krikri-role-tester/logs___1797868140/daixijun_php
- phase: cold (block 8)
- task: Install dependencies
- divergence: bytes differ (9400 B ansible, 838 B krikri)
- first differing line:

  ```
  ansible: fatal: [localhost]: FAILED! => {"changed": false, "failures": ["No package bison-devel available.", "No package bison-devel available.", "No package libmcrypt-devel available.", "No package libzip-devel available.", "No package msgpack-devel available.", "No package openjpeg-devel available.", "No package re2c available.", "mariadb-devel All matches were filtered out by modular filtering for argum...
  krikri:  fatal: [localhost]: FAILED! => {"changed": false, "failures": ["No package bison-devel available.", "No package libmcrypt-devel available.", "No package libzip-devel available.", "No package msgpack-devel available.", "No package openjpeg-devel available.", "No package re2c available.", "mariadb-devel All matches were filtered out by modular filtering for argument: mariadb-devel"], "msg": "Failed ...
  ```

- round versions: krikri 0.9.4018, ansible-playbook [core 2.21.6]
- live: package changes host state (needs a real host)

## Corpus fit

`expected.out` is the ansible side of that one block: what the round itself proves,
with `<WORK>` standing in for each engine's playbook directory in the round and the
round's `testhost` inventory alias rewritten to `localhost`. The banner lost
its `TASK [<role> : ...]` prefix.

This case cannot run in-process, so `live/cases.txt` carries its row for
a real-host round instead of a replay; `task.yml` is the task to run there.
The task body was lifted verbatim from `work/roles/daixijun.php/tasks/prepare.yaml:32`; its parameters are
verbatim, so any role variables they reference are not defined here.

## Divergent block

### ansible

```
TASK [Install dependencies] ****************************************************
[ERROR]: Task failed: Module failed: Failed to install some of the specified packages
Origin: <WORK>/roles/daixijun.php/tasks/prepare.yaml:32:3

30     - not ansible_local.php.version is version(php_version, operator="eq", strict=True)
31
32 - name: Install dependencies
     ^ column 3

fatal: [localhost]: FAILED! => {"changed": false, "failures": ["No package bison-devel available.", "No package bison-devel available.", "No package libmcrypt-devel available.", "No package libzip-devel available.", "No package msgpack-devel available.", "No package openjpeg-devel available.", "No package re2c available.", "mariadb-devel All matches were filtered out by modular filtering for argument: mariadb-devel"], "msg": "Failed to install some of the specified packages", "rc": 1, "results": ["Installed: autoconf-2.69-41.el9.noarch", "Installed: automake-1.16.2-8.el9.noarch", "Installed: bison-3.7.4-5.el9.x86_64", "Installed: brotli-1.0.9-10.el9_8.1.x86_64", "Installed: brotli-devel-1.0.9-10.el9_8.1.x86_64", "Installed: bzip2-devel-1.0.8-11.el9.x86_64", "Installed: cairo-1.17.4-7.el9.x86_64", "Installed: cmake-filesystem-3.31.8-3.el9.x86_64", "Installed: cpp-11.5.0-17.el9_9.x86_64", "Installed: dejavu-sans-fonts-2.37-18.el9.noarch", "Installed: emacs-filesystem-1:27.2-18.el9_9.3.noarch", "Installed: fontconfig-2.14.0-2.el9_1.x86_64", "Installed: fontconfig-devel-2.14.0-2.el9_1.x86_64", "Installed: fonts-filesystem-1:2.0.5-7.el9.1.noarch", "Installed: freetype-2.10.4-10.el9_5.x86_64", "Installed: freetype-devel-2.10.4-10.el9_5.x86_64", "Installed: gcc-11.5.0-17.el9_9.x86_64", "Installed: gcc-c++-11.5.0-17.el9_9.x86_64", "Installed: gd-2.3.2-3.el9_8.1.x86_64", "Installed: gd-devel-2.3.2-3.el9_8.1.x86_64", "Installed: gettext-0.21-8.el9.x86_64", "Installed: gettext-libs-0.21-8.el9.x86_64", "Installed: glib2-devel-2.68.4-29.el9_9.1.x86_64", "Installed: glibc-devel-2.34-290.el9_9.x86_64", "Installed: glibc-headers-2.34-290.el9_9.x86_64", "Installed: graphite2-1.3.14-9.el9.x86_64", "Installed: graphite2-devel-1.3.14-9.el9.x86_64", "Installed: groff-base-1.22.4-10.el9.0.1.x86_64", "Installed: harfbuzz-2.7.4-10.el9.x86_64", "Installed: harfbuzz-devel-2.7.4-10.el9.x86_64", "Installed: harfbuzz-icu-2.7.4-10.el9.x86_64", "Installed: jbigkit-libs-2.1-23.el9.x86_64", "Installed: kernel-headers-5.14.0-741.37.1.el9_9.x86_64", "Installed: langpacks-core-font-en-3.0-16.el9.noarch", "Installed: libICE-1.0.10-8.el9.x86_64", "Installed: libSM-1.2.3-10.el9.x86_64", "Installed: libX11-1.8.12-1.el9_8.1.x86_64", "Installed: libX11-common-1.8.12-1.el9_8.1.noarch", "Installed: libX11-devel-1.8.12-1.el9_8.1.x86_64", "Installed: libX11-xcb-1.8.12-1.el9_8.1.x86_64", "Installed: libXau-1.0.9-8.el9.x86_64", "Installed: libXau-devel-1.0.9-8.el9.x86_64", "Installed: libXext-1.3.4-8.el9.x86_64", "Installed: libXpm-3.5.13-10.el9.x86_64", "Installed: libXpm-devel-3.5.13-10.el9.x86_64", "Installed: libXrender-0.9.10-17.el9_9.1.x86_64", "Installed: libXt-1.2.0-6.el9.x86_64", "Installed: libacl-devel-2.4.0-2.el9.x86_64", "Installed: libattr-devel-2.6.0-2.el9.x86_64", "Installed: libblkid-devel-2.37.4-28.el9_9.1.x86_64", "Installed: libbrotli-1.0.9-10.el9_8.1.x86_64", "Installed: libcurl-devel-7.76.1-44.el9_9.1.x86_64", "Installed: libcurl-minimal-7.76.1-44.el9_9.1.x86_64", "Installed: libevent-devel-2.1.13-1.el9_8.x86_64", "Installed: libffi-devel-3.4.2-8.el9.x86_64", "Installed: libicu-67.1-10.el9_6.x86_64", "Installed: libicu-devel-67.1-10.el9_6.x86_64", "Installed: libjpeg-turbo-2.0.90-7.el9.x86_64", "Installed: libjpeg-turbo-devel-2.0.90-7.el9.x86_64", "Installed: libmount-devel-2.37.4-28.el9_9.1.x86_64", "Installed: libmpc-1.2.1-4.el9.x86_64", "Installed: libpkgconf-1.7.3-10.el9.x86_64", "Installed: libpng-2:1.6.37-17.el9.x86_64", "Installed: libpng-devel-2:1.6.37-17.el9.x86_64", "Installed: libselinux-devel-3.6-4.el9.x86_64", "Installed: libsepol-devel-3.6-3.el9.x86_64", "Installed: libstdc++-devel-11.5.0-17.el9_9.x86_64", "Installed: libtiff-4.4.0-18.el9_8.1.x86_64", "Installed: libtiff-devel-4.4.0-18.el9_8.1.x86_64", "Installed: libwebp-1.2.0-8.el9.x86_64", "Installed: libwebp-devel-1.2.0-8.el9.x86_64", "Installed: libxcb-1.13.1-9.el9.x86_64", "Installed: libxcb-devel-1.13.1-9.el9.x86_64", "Installed: libxcrypt-devel-4.4.18-3.el9.x86_64", "Installed: libxml2-2.9.13-18.el9_9.2.x86_64", "Installed: libxml2-devel-2.9.13-18.el9_9.2.x86_64", "Installed: m4-1.4.19-1.el9.x86_64", "Installed: make-1:4.3-8.el9.x86_64", "Installed: man-pages-6.04-10.el9_8.noarch", "Installed: man-pages-overrides-9.0.0.0-1.el9.0.1.noarch", "Installed: ncurses-6.2-12.20210508.el9.x86_64", "Installed: ncurses-c++-libs-6.2-12.20210508.el9.x86_64", "Installed: ncurses-devel-6.2-12.20210508.el9.x86_64", "Installed: openssl-1:3.5.10-1.el9_9.x86_64", "Installed: openssl-devel-1:3.5.10-1.el9_9.x86_64", "Installed: openssl-fips-provider-1:3.5.10-1.el9_9.x86_64", "Installed: openssl-libs-1:3.5.10-1.el9_9.x86_64", "Installed: pcre-cpp-8.44-4.el9.x86_64", "Installed: pcre-devel-8.44-4.el9.x86_64", "Installed: pcre-utf16-8.44-4.el9.x86_64", "Installed: pcre-utf32-8.44-4.el9.x86_64", "Installed: pcre2-devel-10.40-7.el9_8.x86_64", "Installed: pcre2-utf16-10.40-7.el9_8.x86_64", "Installed: pcre2-utf32-10.40-7.el9_8.x86_64", "Installed: perl-AutoLoader-5.74-484.el9_8.noarch", "Installed: perl-B-1.80-484.el9_8.x86_64", "Installed: perl-Carp-1.50-460.el9.0.1.noarch", "Installed: perl-Class-Struct-0.66-484.el9_8.noarch", "Installed: perl-Data-Dumper-2.174-462.el9.x86_64", "Installed: perl-Digest-1.19-4.el9.0.1.noarch", "Installed: perl-Digest-MD5-2.58-4.el9.x86_64", "Installed: perl-DynaLoader-1.47-484.el9_8.x86_64", "Installed: perl-Encode-4:3.08-462.el9.x86_64", "Installed: perl-Errno-1.30-484.el9_8.x86_64", "Installed: perl-Exporter-5.74-461.el9.noarch", "Installed: perl-Fcntl-1.13-484.el9_8.x86_64", "Installed: perl-File-Basename-2.85-484.el9_8.noarch", "Installed: perl-File-Compare-1.100.600-484.el9_8.noarch", "Installed: perl-File-Copy-2.34-484.el9_8.noarch", "Installed: perl-File-Find-1.37-484.el9_8.noarch", "Installed: perl-File-Path-2.18-4.el9.noarch", "Installed: perl-File-Temp-1:0.231.100-4.el9.noarch", "Installed: perl-File-stat-1.09-484.el9_8.noarch", "Installed: perl-FileHandle-2.03-484.el9_8.noarch", "Installed: perl-Getopt-Long-1:2.52-4.el9.noarch", "Installed: perl-Getopt-Std-1.12-484.el9_8.noarch", "Installed: perl-HTTP-Tiny-0.076-462.el9.noarch", "Installed: perl-IO-1.43-484.el9_8.x86_64", "Installed: perl-IO-Socket-IP-0.41-5.el9.noarch", "Installed: perl-IO-Socket-SSL-2.073-2.el9.noarch", "Installed: perl-IPC-Open3-1.21-484.el9_8.noarch", "Installed: perl-MIME-Base64-3.16-4.el9.x86_64", "Installed: perl-Mozilla-CA-20200520-6.el9.noarch", "Installed: perl-NDBM_File-1.15-484.el9_8.x86_64", "Installed: perl-Net-SSLeay-1.94-4.el9.x86_64", "Installed: perl-POSIX-1.94-484.el9_8.x86_64", "Installed: perl-PathTools-3.78-461.el9.x86_64", "Installed: perl-Pod-Escapes-1:1.07-460.el9.0.1.noarch", "Installed: perl-Pod-Perldoc-3.28.01-461.el9.noarch", "Installed: perl-Pod-Simple-1:3.42-4.el9.noarch", "Installed: perl-Pod-Usage-4:2.01-4.el9.noarch", "Installed: perl-Scalar-List-Utils-4:1.56-462.el9.x86_64", "Installed: perl-SelectSaver-1.02-484.el9_8.noarch", "Installed: perl-Socket-4:2.031-4.el9.x86_64", "Installed: perl-Storable-1:3.21-460.el9.x86_64", "Installed: perl-Symbol-1.08-484.el9_8.noarch", "Installed: perl-Term-ANSIColor-5.01-461.el9.0.1.noarch", "Installed: perl-Term-Cap-1.17-460.el9.0.1.noarch", "Installed: perl-Text-ParseWords-3.30-460.el9.noarch", "Installed: perl-Text-Tabs+Wrap-2013.0523-460.el9.0.1.noarch", "Installed: perl-Thread-Queue-3.14-460.el9.0.1.noarch", "Installed: perl-Time-Local-2:1.300-7.el9.noarch", "Installed: perl-URI-5.09-4.el9_9.noarch", "Installed: perl-Unicode-Normalize-1.27-461.el9.x86_64", "Installed: perl-base-2.27-484.el9_8.noarch", "Installed: perl-constant-1.33-461.el9.0.1.noarch", "Installed: perl-if-0.60.800-48
... truncated, see /home/labros/git_work/krikri-role-tester/logs___1797868140/daixijun_php/cold_ansible.out
```

### krikri

```
TASK [Install dependencies] ****************************************************
[ERROR]: Task failed: Module failed: Failed to install some of the specified packages
Origin: <WORK>/roles/daixijun.php/tasks/prepare.yaml:32:3

30     - not ansible_local.php.version is version(php_version, operator="eq", strict=True)
31
32 - name: Install dependencies
     ^ column 3

fatal: [localhost]: FAILED! => {"changed": false, "failures": ["No package bison-devel available.", "No package libmcrypt-devel available.", "No package libzip-devel available.", "No package msgpack-devel available.", "No package openjpeg-devel available.", "No package re2c available.", "mariadb-devel All matches were filtered out by modular filtering for argument: mariadb-devel"], "msg": "Failed to install some of the specified packages", "rc": 1, "results": []}

```
