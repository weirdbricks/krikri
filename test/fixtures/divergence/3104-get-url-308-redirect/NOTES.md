# 3104 - viniciusfs.vagrant get_url fails on an HTTP 308 redirect

- Issue: https://github.com/weirdbricks/krikri/issues/3104
- Role: `viniciusfs.vagrant` (ubuntu), round round29961369
- Class: tier-1 behaviour (task failure and exit code)

## What diverged

The role's `get_url` task for `vagrant_download_page` received an HTTP 308
Permanent Redirect. Real ansible followed it and downloaded the page
(changed on cold, ok on warm); krikri failed the task with
`"msg": "Request failed", "response": "HTTP Error 308: Permanent Redirect",
"status_code": 308`, exiting 2.

## Why

`HTTPDownload` hardcoded urllib's pre-3.11 redirect set (301/302/303/307)
regardless of the target's Python. Python 3.11 added
`HTTPRedirectHandler.http_error_308`, and ansible's `urls.py` only shims
308 for older interpreters when the attribute is missing; its
`redirect_request` still refuses 308 there. On the round's target
(Python >= 3.11) urllib follows the 308, so krikri now asks the shared
`UrllibRedirect.follows_308_for(vars)` and follows 308 only when the
target interpreter is 3.11+ (same shared helper routes `apt_key`'s manual
curl hop loop).

## Fixture

`playbook.yml` runs the issue's failing `get_url` task against this case's
own loopback 308 server (`redirect_server.py`), pinned to the target's
`/usr/bin/python3` (>= 3.11). `expected.out` is `bin/krikri-capture-case`'s
capture from ansible-core 2.21.6.
