# #2598 - ansible.builtin.uri's response assembly diverges from ansible-core 2.21.6

- Issue: https://github.com/weirdbricks/krikri/issues/2598

**What diverged.** Auditing `ansible.builtin.uri` against the real module
(2.21.6) found nine separate byte-level gaps in how the plugin reports a
response:

1. An error status outside `status_code` reported the success leg's
   `OK (N bytes)` msg where urllib's HTTPError leg supplies
   `HTTP Error 404: Not Found`.
2. The same HTTPError leg is what makes an error status INSIDE
   `status_code` succeed - with `redirected: false`, urllib's msg, and
   fetch_url's stored `body` key when the module did not read the body.
   krikri reported `OK (N bytes)` and dropped `body`.
3. A 3xx the module does not follow (no `Location`, `follow_redirects:
   none`, or a non-GET/HEAD method under `safe`) is that same HTTPError
   leg, so its msg is `HTTP Error 302: ...`, it carries no
   `cookies`/`cookies_string`, no synthesized empty `content_type`, and its
   `location` key is `urljoin()`ed against the request URL.
4. `maybe_json` comes from `parse_content_type`, which lowercases and
   honours a `+json` structured suffix, so `application/vnd.api+json` fills
   the `json` key.
5. `headers:` is a dict param, so a plain string goes through Ansible's
   `check_type_dict` (`k=v,k2=v2` or JSON/literal dict); krikri parsed only
   JSON and crashed the request with a JSON lexer error for the
   `key=value` form.
6. `creates:`/`removes:` use `exit_json(stdout=..., changed=False)`, so the
   registered result carries `stdout`/`stdout_lines` and NO `msg` (krikri
   added one).
7. `url_password` is a `no_log` param, so uri.py runs
   `sanitize_keys(uresp, no_log_values, NO_MODIFY_KEYS)` and
   `AnsibleModule._return_formatted` runs `remove_values` - renaming keys
   and replacing every string/int value that contains the secret, content
   included.
8. With `return_content`, a body that is not valid UTF-8 becomes
   surrogateescape text and 2.21 refuses to deserialize the module result
   ("Refusing to deserialize an invalid UTF8 string value: ...").
9. `unredirected_headers` is a list param whose literal YAML form is
   comma-joined on the plugin wire; krikri only accepted the JSON array
   text, so it never dropped the header on the redirect hop.
10. `body_format: form-urlencoded` uses uri.py's `kv_list` +
    `urlencode(..., doseq=True)` (the documented list-of-tuples form and
    list-valued mapping members), where krikri only handled a flat JSON
    object.

**Fixture.** `playbook.yml` runs one task per divergence against a loopback
stub whose routes answer with pinned `Date`/`Server` headers, so the
transcripts compare byte for byte.

**Fix.** `plugins/uri.cr` builds its result from the leg that produced the
response, as uri.py does.

**Known residue (not reproduced here).**

- `timeout: 0` is degenerate in urllib (non-blocking connect): real reports
  `<urlopen error [Errno 115] Operation now in progress>` (or the target's
  own errno), krikri a read timeout.
- `http_agent: ''` makes urllib fall back to its own `Python-urllib/<x.y>`
  User-Agent, which is a property of the managed host's interpreter rather
  than of the module.
- A non-string `body:` with `body_format: raw` crashes urllib
  (`An unknown error occurred: can't concat str to bytes`); krikri sends the
  wire's JSON text instead. The TypeError text is a CPython/urllib internal.
- `status_code: '["404"]'` (a literal STRING that looks like a JSON array)
  is comma-split by check_type_list and fails int conversion in Ansible; the
  plugin wire cannot tell it from a templated list's JSON text, which krikri
  decodes as a list.
- `body_format: form-multipart`, HTTP(S) proxies from the environment, and
  `~/.netrc` credentials are not implemented by the plugin at all.
