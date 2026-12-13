# #2625 - get_url ignores the username/password aliases and the URL's userinfo

- Issue: https://github.com/weirdbricks/krikri/issues/2625
- Class: `kpg:get_url` review; found by an A/B sweep against real
  ansible-core 2.21.6, not by a stats row.
- Tasks: `ansible.builtin.get_url` with `username:`/`password:`,
  with `url_username:`/`url_password:`, and with `http://user:pass@host/...`

**What diverged.** Against an endpoint that answers 401 unless it sees the
Basic credentials, real get_url authenticated all three tasks; krikri failed
each with `"msg": "Request failed", "status_code": 401`.

Two separate reasons, both in `get_url`'s own option reading:

1. `username:`/`password:` are the argument-spec ALIASES of
   `url_username`/`url_password` (`url_argument_spec()` sets
   `argument_spec['url_username']['aliases'] = ['username']`). AnsibleModule
   resolves an alias into the canonical key; krikri's validator resolves it for
   its own checks, but the plugin still receives the caller's own spelling, so
   `@params["url_username"]?` was nil and no credentials were sent. copy/file
   read both spellings for attr/attributes the same way.
2. A URL carrying its own userinfo (`http://user:pass@host/path`, the form
   get_url's own documentation advertises) supplies credentials to urllib's
   auth handler. krikri parsed userinfo only to mask it in the reported `url:`,
   never to authenticate.

The fix reads either spelling and falls back to the URL's userinfo when no
explicit parameter is given (explicit parameters win, like fetch_url's own
arguments).

## Corpus fit

The endpoint is the case's own `auth_mirror.py` on loopback - Basic auth
required, 401 with a `WWW-Authenticate: Basic` challenge otherwise - started by
the play and killed at its end, so the case needs no network and leaves no
listener behind. The three tasks are the three ways real ansible finds the
credentials; each reports only `status_code`/`changed`, so nothing volatile
lands in the transcript. The embedded-credentials task also prints its
registered `url:`, which both engines mask to `http://****:****@...`.
