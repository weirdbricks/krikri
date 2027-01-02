#!/usr/bin/env crystal

require "json"
require "big"
require "http/client"
require "compress/gzip"
require "uri"
require "base64"
require "system/user"
require "system/group"
require "../src/krikri/base_plugin"
require "../src/krikri/py_dump"
require "../src/krikri/plugin_helpers/url_preflight"
require "../src/krikri/plugin_helpers/url_mask"
require "../src/krikri/plugin_helpers/socket_connect"
require "../src/krikri/plugin_helpers/fetch_url_failure"
require "../src/krikri/plugin_helpers/http_response_compat"
require "../src/krikri/plugin_helpers/tls_backend"
require "../src/krikri/plugin_helpers/strict_utf8_response"
require "../src/krikri/python_literal"

module Krikri
  # uri plugin (ansible.builtin.uri) - makes an HTTP request (API calls,
  # health checks, webhooks). Native HTTP::Client, same rationale as
  # get_url.cr's own doc comment: this plugin binary already runs on
  # whichever host (local or remote) the task targets, so no remote_exec
  # fallback is needed.
  #
  # Ansible's own uri module does NOT support check mode at all - even
  # a plain GET is skipped outright under --check ("This action (uri) does
  # not support check mode.", verified against a ansible-playbook
  # --check run, not assumed) - so this doesn't special-case GET/HEAD the
  # way an initial reading of the docs might suggest; every method skips.
  #  `changed:` is always false, EXCEPT for the one stateful case
  #  Ansible's own module has: `dest:` file writing - and there, live-
  #  verified against ansible-core 2.19.4 (see the dest: block below),
  #  Ansible reports `changed: true` on EVERY 200 run with a writable
  #  status, even when the response body is byte-identical to what's
  #  already on disk (uri.py's write_file() skips the physical move on a
  #  SHA1 match, but main() sets resp['changed'] = True unconditionally
  #  right after it). The physical write itself is still skipped on
  #  identical content, exactly like Ansible's atomic_move-only-on-
  #  checksum-mismatch.
  #
  #  The idempotency half of that story: when `dest:` already exists as a
  #  FILE (a directory dest gets no such header), real uri.py passes the
  #  file's mtime to fetch_url as last_mod_time, which becomes an
  #  `If-Modified-Since: <HTTP-date GMT>` request header (urls.py's
  #  rfc2822_date_string, live-verified). A 304 response then skips the
  #  write entirely and `changed:` stays false - so the warm run of a
  #  role fetching an unchanging file (claranet.postgresql's apt key,
  #  round 981032) reports `ok` in Ansible, not `changed`. A 304
  #  reaches the module as urllib's HTTPError (urllib raises for every
  #  non-2xx it has no handler for), so the result msg carries urllib's
  #  "HTTP Error 304: Not Modified" string while the task itself still
  #  succeeds when 304 is in status_code. `force: true` replaces the
  #  header with `cache-control: no-cache` (urls.py's if/elif), and a
  #  user-supplied If-Modified-Since header wins over ours, matching
  #  urls.py's add_header ordering.
  class UriPlugin < BasePlugin
    # ansible.builtin.uri's `type: bool` options, in the real argument-spec
    # declaration order (ansible-doc -j ansible.builtin.uri). Validated at
    # module setup by BasePlugin#validate_bool_params! - see its block
    # comment for the real-Ansible semantics and message wording.
    protected def bool_params : Array(String)
      %w[decompress force force_basic_auth remote_src return_content unsafe_writes use_gssapi
        use_netrc use_proxy validate_certs]
    end

    MAX_REDIRECTS = 10

    # real uri.py's timeout: argument default, from the module's own
    # argument spec (the connect and read timeouts are both set from it).
    DEFAULT_TIMEOUT_SECONDS = 30

    # ansible.builtin.uri's NO_MODIFY_KEYS: the top-level (and nested) keys
    # sanitize_keys leaves NAMED as they are. Their VALUES are still run
    # through remove_values (live-verified vs 2.21.6: content_type keeps its
    # key while "application/json" becomes "********pplic********tion/json").
    NO_MODIFY_KEYS   = %w[msg exception warnings deprecations failed skipped changed rc stdout stderr elapsed path location content_type]
    NO_LOG_REDACTION = "********"
    NO_LOG_SENTINEL  = "VALUE_SPECIFIED_IN_NO_LOG_PARAMETER"

    # urllib's http_error_302 raises an HTTPError when the redirect budget
    # runs out, carrying the last redirect's status code and the "infinite
    # loop" wording fetch_url turns into info['msg'] - not a -1 connection
    # failure. The response headers ride along the way real's HTTPError
    # (e.info()) does.
    class RedirectLoopError < Exception
      getter status_code : Int32
      getter headers : HTTP::Headers
      # fetch_url's HTTPError leg stores e.read() on info['body']; uri.py's
      # maybe_output decides later whether that body reaches the result.
      getter body : String

      def initialize(@status_code : Int32, reason : String, @headers : HTTP::Headers, @body : String)
        super("HTTP Error #{@status_code}: The HTTP server returned a redirect error that would lead to an infinite loop.\nThe last 30x error message was:\n#{reason}")
      end
    end

    # A socket timeout AFTER the connection was established: urllib raises
    # it past its URLError wrapper, so fetch_url's OSError branch words the
    # whole message "Connection failure: <str(ex)>" (urls.py). It is not the
    # connect timeout, a URLError whose msg reads "<urlopen error timed
    # out>" - see #request.
    class ReadTimeoutError < Exception
    end

    def execute : PluginResult
      # uri's own Ansible action plugin opts out of check mode
      # (`_supports_check_mode = False` in plugins/action/uri.py), so
      # ActionBase.run raises AnsibleActionSkip before the action body
      # runs - ahead of the controller-side src: staging and of every
      # module-side check below. An invalid bool: or a missing url:
      # therefore never fails under --check; it skips (live-verified vs
      # 2.21.6, registered result {changed, failed, skipped, msg}).
      if true?(@params["_ansible_check_mode"]?)
        invoked = @params["_module_name"]? || "ansible.builtin.uri"
        return PluginResult.new(changed: false, failed: false, msg: "This action (#{invoked}) does not support check mode.", skipped: true,
          key_order: ["skipped", "msg", "changed"])
      end

      validate_bool_params!
      url = @params["url"]?
      return PluginResult.new(changed: false, failed: true, msg: "missing required argument: url") unless url

      # url_username:/url_password:'s documented aliases (user:/password:) -
      # real uri.py's argument_spec registers them, and its own EXAMPLES
      # use the short forms (the JIRA and Jenkins tasks pass user:/
      # password:). Blank resolves to unset, matching Python's truthiness
      # in _configure_auth's `if username:`.
      username = ["url_username", "user"].compact_map { |param_name| @params[param_name]? }.reject(&.empty?).first?
      password = ["url_password", "password"].compact_map { |param_name| @params[param_name]? }.reject(&.empty?).first? || ""

      # ansible's _configure_auth (module_utils/urls.py) falls back to the
      # URL's own userinfo when no url_username: was given, and requests -
      # and reports - the URL with that userinfo stripped. It is the same
      # in 2.19; ftp URLs keep theirs because that path returns first.
      # (The percent-decoding of the credentials the Python original does
      # is not reproduced; an encoded userinfo is used verbatim.)
      masked_url = PluginHelpers::UrlMask.mask(url)
      if username.nil? && !url.starts_with?("ftp:") && (stripped = strip_url_userinfo(url))
        url, url_username, url_password = stripped
        username = url_username
        password = url_password
      end

      # Ansible's uri ACTION plugin (its src: staging and its non-mapping
      # form-multipart body guard) runs before the module and therefore
      # before every check below - ArgspecValidator's action-level pass
      # is where those live, so they also fire ahead of the
      # mutually_exclusive validation here (live-verified: `src:`
      # pointing at a file the controller cannot see plus a `body:`
      # reports the controller-side "Could not find or access", while the
      # same pair with an EXISTING src reports "parameters are mutually
      # exclusive: body|src").

      # src: and body: are mutually exclusive (real uri.py's
      # mutually_exclusive=[['body', 'src']]; failure text live-verified
      # against ansible-core 2.19.4).
      if @params["src"]? && @params["body"]?
        return PluginResult.new(changed: false, failed: true, msg: "parameters are mutually exclusive: body|src")
      end

      method = (@params["method"]? || "GET").upcase
      # Real uri.py validates the method AFTER uppercasing (`method =
      # module.params['method'].upper()` then `^[A-Z]+$`), so "get" is
      # accepted but a multi-word or non-alpha method fails outright.
      unless method.matches?(/\A[A-Z]+\z/)
        return PluginResult.new(changed: false, failed: true, msg: "Parameter 'method' needs to be a single word in uppercase, like GET or POST.")
      end

      # The module-side twin of the action plugin's guard (real uri.py's
      # own body_format == 'form-multipart' branch, running
      # prepare_multipart on the body): a non-mapping body fails HERE for
      # a remote_src: true task (which is the one shape the action plugin
      # skips), before creates:/removes: are even looked at -
      # live-verified, a task whose removes: file does not exist (which
      # would otherwise skip with ok) fails on the body instead. Note this
      # check is NOT limited to remote_src: true: a remote_src: false
      # task with a non-mapping body fails here only if the action plugin
      # did not already reject it (e.g. under a check-mode skip, which
      # raises before the module runs at all).
      if body_format? == "form-multipart"
        if type_name = non_mapping_body_type_name
          return PluginResult.new(changed: false, failed: true,
            msg: "failed to parse body as form-multipart: Mapping is required, cannot be type #{type_name}")
        end
      end

      # status_code: real uri types it as a LIST of ints (default [200]).
      # A templated list value (e.g. "{{ range(100, 600) | list }}")
      # arrives as its JSON text ([100, 101, ...]) - a comma-split of that
      # crashes on the leading "[" before any request runs (round 5460281,
      # perimeterd.perimeterd). Parse the JSON form when present; a plain
      # string keeps the comma-split.
      status_codes = begin
        raw_status = @params["status_code"]? || "200"
        if raw_status.lstrip.starts_with?('[')
          Array(JSON::Any).from_json(raw_status).map { |value| decimal_int(value.as_s? || value.to_s) }
        else
          raw_status.split(",").map { |part| decimal_int(part.strip) }
        end
      end

      # creates:/removes: idempotency short-circuit, same semantics as
      # command's (exist → skip / not-exist → skip). Real uri.py exits
      # with a stdout (not msg!) field - live-verified result shape:
      # {changed: false, stdout: "skipped, since '/etc/hostname' exists",
      # stdout_lines: [...]} and NO msg - uri.py's exit_json only passes
      # stdout/changed, the controller derives stdout_lines and backfills
      # failed, so an added msg would be an extra key (live-verified vs
      # 2.21.6).
      if creates = @params["creates"]?
        creates_path = expand_tilde(creates)
        if File.exists?(creates_path)
          skip_text = "skipped, since '#{creates_path}' exists"
          return PluginResult.new(changed: false, failed: false, stdout: skip_text, stdout_lines: [skip_text])
        end
      end
      if removes = @params["removes"]?
        removes_path = expand_tilde(removes)
        unless File.exists?(removes_path)
          skip_text = "skipped, since '#{removes_path}' does not exist"
          return PluginResult.new(changed: false, failed: false, stdout: skip_text, stdout_lines: [skip_text])
        end
      end

      # POST body from a file (real uri.py: `data = open(src, 'rb')`),
      # read INSIDE its uri() helper - i.e. after the creates:/removes:
      # short-circuits above (live-verified: a remote_src: true task whose
      # creates: file exists skips with ok without ever reporting the
      # missing src). The plugin binary runs on the target host, so this
      # reads the plugin-host filesystem - identical to remote_src: true.
      # Ansible's failure here is its own fail_json with elapsed and NOTHING
      # else: no url, no status, no redirected.
      src_body = nil
      if src = @params["src"]?
        begin
          src_body = File.read(expand_tilde(src))
        rescue IO::Error
          # IO::Error, not File::Error: a src: that is a DIRECTORY raises
          # the plain IO::Error (File::Error is its SUBCLASS, so the
          # narrower rescue never caught it and the plugin crashed with
          # "Plugin execution failed: read (...): Is a directory") -
          # Ansible fails the task with exactly this msg instead
          # (live-verified vs 2.19.11: a remote_src: true task with a
          # directory src).
          return PluginResult.new(changed: false, failed: true, msg: "Unable to open source file #{src}", elapsed: 0)
        end
      end

      start = Time.instant
      # Cookies accumulate across the whole redirect chain (Ansible's
      # HTTPCookieProcessor feeds every hop's response into one jar),
      # collected in response order - see #response_cookies.
      cookie_acc = [] of {String, String}
      # Real uri.py: when dest is already a regular FILE (checked on the
      # ORIGINAL dest, before any directory-filename resolution), the
      # file's mtime goes to fetch_url as last_mod_time and comes out as
      # an If-Modified-Since header; a 304 then leaves the file alone
      # and changed: stays false. A directory dest gets no header.
      last_mod_time = nil
      if dest_param = @params["dest"]?
        dest_path = expand_tilde(dest_param)
        if dest_info = File.info?(dest_path)
          last_mod_time = dest_info.modification_time if dest_info.file?
        end
      end
      # Ansible's fetch_url builds the SSL context and resolves the
      # gssapi handler BEFORE urllib parses the URL, so a bad ciphers:
      # list, an unusable ca_path:/client_cert:/client_key: or
      # use_gssapi: on a host without python-gssapi fails before any
      # request - and only a request that survives all of it can reach
      # urllib's scheme-less-URL ValueError ("unknown url type: '<url>'",
      # live-verified vs 2.19.11 message and result keys: no
      # elapsed/redirected/content). It sits here, after the
      # creates:/removes: short-circuits (a task whose creates: file
      # exists skips with ok whatever its URL or ciphers say -
      # live-verified) and after the src: read.
      if failure = PluginHelpers::URLPreflight.check(
           url,
           method: method,
           ciphers: tls_ciphers,
           ca_path: @params["ca_path"]?,
           client_cert: @params["client_cert"]?,
           client_key: @params["client_key"]?,
           use_gssapi: true?(@params["use_gssapi"]?, default: false),
         )
        return preflight_failure_result(failure, url, status_codes)
      end
      # The response assembly below also runs for an HTTPError: urllib
      # raises for every status it has no handler for (a 3xx it did not
      # follow, a 304, every >= 400), fetch_url catches it as an HTTPError
      # leg carrying that status/reason/headers/body, and uri.py still
      # builds its resp from it - so a status the task lists in status_code
      # SUCCEEDS with msg "HTTP Error N: <reason>" (live-verified vs 2.21.6,
      # including the redirect-over-limit HTTPError urllib raises).
      redirected = false
      final_url = url
      reason = ""
      http_error_info_msg = nil
      begin
        status, headers, body, redirected, final_url, reason = request(url, method, username, password, src_body, last_mod_time: last_mod_time, cookie_acc: cookie_acc)
      rescue ex
        if loop_error = ex.as?(RedirectLoopError)
          status = loop_error.status_code
          headers = loop_error.headers
          body = loop_error.body
          http_error_info_msg = loop_error.message
        else
          # A scheme Ansible's urllib has no handler for never reaches uri.py's
          # resp assembly - urlopen raises URLError("unknown url type: X")
          # and fetch_url turns it into the status -1 shape. Schemes urllib
          # DOES open (file:, data:) hit the opposite wall: the response
          # carries no HTTP status, so uri.py's `resp['status'] =
          # int(resp['status'])` crashes the module with int()'s own
          # TypeError text (live-verified vs 2.19.11 for file:///etc/hostname -
          # the registered result is exactly {failed, changed, exception, msg}
          # with that message, and no url/status/elapsed/redirected at all).
          # ftp(s) keeps its krikri-side failure: Ansible would attempt the FTP
          # protocol itself, which this engine does not implement.
          parsed_url = begin
            URI.parse(url)
          rescue
            nil
          end
          scheme = parsed_url.try { |parsed| parsed.scheme.try(&.downcase) } || ""
          if TLSBackend.certificate_error?(ex) && parsed_url &&
             (reason = TLSBackend.certificate_verify_reason(parsed_url))
            return failed_request_result(
              "Status code was -1 and not #{status_codes}: Request failed: <urlopen error [SSL: CERTIFICATE_VERIFY_FAILED] certificate verify failed: #{reason} (_ssl.c:1147)>", url, start)
          end
          case scheme
          when "file", "data"
            return PluginResult.module_crash(
              "int() argument must be a string, a bytes-like object or a real number, not 'NoneType'",
              key_order: ["failed", "changed", "exception", "msg"],
              include_detail: false,
            )
          when "http", "https", "ftp"
            # fall through to the ordinary failure shapes below
          else
            return failed_request_result(
              "Status code was -1 and not #{status_codes}: Request failed: <urlopen error unknown url type: #{scheme}>", url, start)
          end
          # Ansible's uri result ALWAYS carries a status field, even when
          # the request dies before any HTTP response: its fetch_url() info
          # dict is initialized with status=-1 and stays there on connection
          # failures (refused/DNS/timeout). Omitting it here turned a role's
          # `when: r.status == 200` into a hard "object has no attribute
          # 'status'" evaluation error instead of a normal skip
          # (levonet.ci_registry_rm_container divergence).
          # The same failed result carries content: "" - real uri.py merges
          # fetch_url's body ('' when there was no response) into resp before
          # fail_json - but ONLY when return_content asked for it (uri.py's
          # own fail_json(content=u_content, **uresp) vs fail_json(**uresp)),
          # live-verified against ansible-core 2.19: a return_content: false
          # connection-refused result is {"status": -1, "elapsed": 0,
          # "msg": "Status code was -1 and not [200]: Request failed: ...",
          # "redirected": false} with no content key, and the
          # return_content: true one adds "content": "" (a role's
          # failed_when reading the registered result's .content,
          # geerlingguy.node_exporter's "'Metrics' not in
          # metrics_output.content", round 970310, needs exactly that).
          # What follows "Request failed: " is urllib's own wording: a refused
          # connect reads "<urlopen error [Errno 111] Connection refused>"
          # (live-verified against ansible-core 2.19.11), which `request` has
          # already rebuilt from a re-probe - Crystal's connect reports the
          # wrong errno for it.
          #
          # A socket abort is the exception: urls.py words those itself
          # ("Connection failure: <str(ex)>"), so fetch_url's info['msg'] is
          # neither a URLError nor wrapped in "Request failed: " - the same
          # text get_url reports for the same host (live-verified vs 2.21.6:
          # "Status code was -1 and not [200]: Connection failure: Remote end
          # closed connection without response"). A post-connect read timeout
          # is the same OSError leg ("Connection failure: timed out").
          return failed_request_result(
            "Status code was -1 and not #{status_codes}: #{fetch_url_msg(ex)}", url, start)
        end
      end
      elapsed = (Time.instant - start).total_seconds.to_i

      failed = !status_codes.includes?(status)
      # urllib raises HTTPError for every status it has no handler for - not
      # just 4xx/5xx but also a 3xx it did not follow (no Location, redirects
      # off, a non-GET/HEAD method under follow_redirects: safe) and a 304 -
      # and fetch_url's error leg updates only msg/body/status, never the
      # `url` its info dict was seeded with. So a task that failed reports the
      # ORIGINAL request url (never the redirect target), and redirected:
      # false, because that seeded url is exactly the masked request url the
      # comparison uses - even when the redirect leading to the error WAS
      # followed (issue #2495: us.archive.ubuntu.com answers 301 /ubuntu ->
      # /ubuntu/ and then 403, so real reports the bare /ubuntu with
      # redirected: false where krikri reported the redirect target with
      # redirected: true). That leg is also the one whose msg is urllib's own
      # str(HTTPError) - "HTTP Error 404: Not Found" - which uri.py appends
      # after "Status code was ..."; the success leg's msg is the byte count
      # from the Content-Length HEADER ("OK (N bytes)", "OK (unknown bytes)"
      # when chunked), not the decoded body's size (a gzip response reports
      # its compressed length, live-verified vs 2.21.6).
      http_error_leg = status >= 300
      return_content = true?(@params["return_content"]?)
      maybe_json = json_content_type?(headers)
      # uri.py's maybe_output decides whether the body is actually READ: only
      # then does the module's content come from info['body'] (the HTTPError
      # leg already consumed and closed the response stream, so a read there
      # always falls back to that stored body); otherwise content is the
      # response object itself. That is why an HTTPError whose status the task
      # accepts, without return_content/json, keeps fetch_url's `body` key in
      # the result.
      maybe_output = maybe_json || return_content || failed
      content_length = headers["Content-Length"]?
      info_msg = if http_error_leg
                   http_error_info_msg || "HTTP Error #{status}: #{http_reason(status, reason)}"
                 else
                   "OK (#{content_length || "unknown"} bytes)"
                 end
      msg = failed ? "Status code was #{status} and not #{status_codes}: #{info_msg}" : info_msg

      result = PluginResult.new(changed: false, failed: failed, msg: msg,
        url: http_error_leg ? masked_url : final_url, status: status)

      if dest_param = @params["dest"]?
        dest = expand_tilde(dest_param)
        # dest: pointing at a DIRECTORY lands the file under a name taken
        # from Content-Disposition's filename param, then the URL's own
        # basename, then "index.html" (real uri.py's get_response_filename
        # fallback chain; live-verified the Content-Disposition leg). Note
        # `path:` in the result is set even when nothing was written.
        dest = File.join(dest, response_filename(headers, final_url)) if Dir.exists?(dest)
        if !failed && status != 304
          # Live-verified against ansible-core 2.19.4: changed: true on
          # EVERY 200 dest: run, even when the file already holds
          # identical content (uri.py sets resp['changed'] = True
          # unconditionally after write_file, whose SHA1 check only
          # gates the physical move). The 304 leg (no write at all,
          # changed: stays false) is what makes the warm rerun of a
          # dest: fetch idempotent - that header comes from the
          # last_mod_time computed before the request above.
          # The bytes write_file receives: the READ content when maybe_output
          # asked for it, otherwise the still-unread response for a success
          # leg - and for an HTTPError leg the already-consumed response
          # object, which copyfileobj turns into a zero-byte file
          # (live-verified vs 2.21.6: a 404 listed in status_code with dest:
          # leaves an empty file).
          write_dest(dest, maybe_output || !http_error_leg ? body : "")
          result.changed = true
          apply_file_attributes(dest)
        end
        result.extra["path"] = JSON::Any.new(dest)
        # AnsibleModule._return_formatted's add_path_info: ANY
        # result carrying a path: whose file exists gets the file-common
        # stat keys merged in - including a 304 run (nothing was written
        # but the dest file exists) and a failed run over an existing
        # dest. Live-verified: the 304 result carries owner/group/mode/
        # size/state/uid/gid exactly like the 200 one.
        apply_dest_file_keys(result, dest)
      end

      result.extra["elapsed"] = JSON::Any.new(elapsed)
      # 2.21 compares the final URL against the MASKED request URL
      # (uri.py's `resp['redirected'] = info['url'] != masked_url`), so a
      # URL carrying credentials reports redirected: true whether or not a
      # redirect happened - the stripped request URL can never equal the
      # "****" form. Without credentials this is the plain redirect flag.
      # The HTTPError leg never leaves redirected: false: its info['url'] IS
      # the masked request url, so the comparison cannot come out true.
      apply_response_extras(result, headers, body,
        http_error_leg ? false : (redirected || final_url != masked_url), maybe_json, masked_url)
      # fetch_url's HTTPError leg keeps the error body under info['body']
      # unless uri.py's content read popped it (only when maybe_output ran),
      # so a task accepting an error status without asking for content
      # registers a `body` key carrying that raw body (live-verified vs
      # 2.21.6). An invalid-UTF-8 body is refused at serialization, exactly
      # like the content key below.
      result.extra["body"] = JSON::Any.new(body) if http_error_leg && !maybe_output
      # Real fetch_url parses the cookie jar into
      # the result on every response urllib returns normally: cookies
      # (name -> value dict) and cookies_string ("name=value; name2=value2"),
      # both ALWAYS present - empty dict/"" when no Set-Cookie came back.
      # Live-verified against ansible-core 2.19.11: values are kept raw
      # (a quoted value stays quoted in both keys), response order is
      # kept, and the two keys land between the transmogrified response
      # headers and msg. The HTTPError leg never populates the jar keys
      # (it catches before the cookie processor sees the response), so a
      # 3xx/304/4xx result carries neither - even when the task accepts
      # that status.
      if !http_error_leg
        cookie_dict = {} of String => JSON::Any
        cookie_acc.each { |(name, value)| cookie_dict[name] = JSON::Any.new(value) }
        result.extra["cookies_string"] = JSON::Any.new(cookie_dict.map { |name, value| "#{name}=#{value}" }.join("; "))
        result.extra["cookies"] = JSON::Any.new(cookie_dict)
      end
      # Ansible's registered uri order (live-verified vs 2.19.11 via
      # `{{ r | to_json }}`): content (only with return_content -
      # exit_json's/fail_json's leading kwarg), redirected, url, status,
      # then EVERY response header transmogrified in response order, then
      # msg, body (the HTTPError leg's stored body), elapsed, changed, path
      # (dest:), json (json body - appended after path by uresp), then
      # add_path_info's stat block. The response headers vary per server, so
      # the order list is built per request. A failing status keeps the same
      # order - uri.py builds `uresp` from one resp dict whichever branch
      # formats it, so fail_json's kwargs arrive in exactly the exit_json
      # sequence (live-verified vs 2.21.6, issue #2495).
      order = [] of String
      order << "content" if result.extra.has_key?("content")
      order += ["redirected", "url", "status"]
      headers.each { |name, _| order << name.gsub("-", "_").downcase }
      order << "cookies_string" if result.extra.has_key?("cookies_string")
      order << "cookies" if result.extra.has_key?("cookies")
      order << "msg"
      order << "body" if result.extra.has_key?("body")
      order += ["elapsed", "changed"]
      order << "path" if result.extra.has_key?("path")
      order << "json" if result.extra.has_key?("json")
      order += ["uid", "gid", "owner", "group", "mode", "state", "secontext", "size"]
      result.key_order = order
      # uri.py's sanitize_keys + AnsibleModule._return_formatted's
      # remove_values, both keyed off the module's no_log params (only
      # url_password carries no_log). sanitize_keys renames result KEYS
      # (NO_MODIFY_KEYS exempt) and remove_values rewrites every string,
      # int and float VALUE - content included (live-verified vs 2.21.6:
      # url_password: a turns "status" into "st********tus",
      # "application/json" into "********pplic********tion/json", the url
      # value into "htt********://..." and the json body key "a" into
      # VALUE_SPECIFIED_IN_NO_LOG_PARAMETER).
      unless (secrets = no_log_secrets).empty?
        result.msg = sanitize_no_log!(result, result.msg, secrets)
      end
      # ansible-core 2.21 refuses to deserialize a module result string that
      # still carries surrogateescape's lone surrogates. The two emitters are
      # the return_content body and the HTTPError leg's stored `body`, whose
      # raw bytes to_text()s into surrogates (live-verified vs 2.21.6). The
      # refusal replaces the whole result, but only after dest: was written.
      refusal_body = (return_content || (http_error_leg && !maybe_output)) ? body : nil
      if (raw = refusal_body) && !raw.valid_encoding?
        if refusal = PluginHelpers::StrictUtf8Response.refusal_result(raw.to_slice)
          return refusal
        end
      end
      result
    end

    # Writes the response body to `dest:` unless the file already
    # contains identical content - mirrors Ansible's own uri
    # module (a SHA1 comparison gates only the physical atomic_move,
    # not the reported `changed:` - see the dest: block in #execute for
    # the live-verified semantics).
    private def write_dest(dest : String, content : String) : Bool
      return false if File.exists?(dest) && File.read(dest) == content

      creating = !File.exists?(dest)
      File.write(dest, content)
      # AnsibleModule.atomic_move resets a NEWLY created dest to
      # 0666 & ~umask (the mkstemp temp it renames from is 0600); an
      # existing dest keeps its own mode/owner there.
      File.chmod(dest, 0o666 & ~creation_umask) if creating
      true
    end

    private def apply_response_extras(result : PluginResult, headers : HTTP::Headers, body : String, redirected : Bool, maybe_json : Bool, base_url : String) : Nil
      result.extra["redirected"] = JSON::Any.new(redirected)

      # Ansible's uri module merges EVERY response header into the
      # result, transmogrified the way its own comment puts it: "replacing
      # '-' with '_', since variables don't work with dashes" and
      # lowercased ("headers are title cased. Lowercase them to be
      # compatible with the python2 behaviour") - `ukey = key.replace("-",
      # "_").lower()`. So `Content-Disposition` is exposed as
      # `content_disposition`, `X-Frame-Options` as `x_frame_options`,
      # etc., and a role may read `head_query.content_disposition`
      # directly (gantsign.postman does exactly this to resolve the
      # "latest" download filename from a HEAD request - previously
      # missing here, the read hit "'head_query.content_disposition' is
      # undefined" and failed the task where Ansible rc=0'd).
      # Core keys (status/url/changed/...) can't be clobbered by a header
      # name - none of them contain a dash - and content_type/location
      # keep their existing, already-correct values below.
      headers.each do |name, values|
        ukey = name.gsub("-", "_").downcase
        # A response can repeat a header (textbelt.com's Server-Timing comes
        # back as Cloudflare's `cfCacheStatus;desc="DYNAMIC"` and fly.io's
        # `cfEdge;...` separately). urls.py's fetch_url is deliberately not
        # lossy about that: it appends each repeat to the key with ', ', so
        # Ansible's `server_timing` carries both values in response order.
        result.extra[ukey] = JSON::Any.new(values.join(", "))
      end

      # uri.py urljoin()s the Location header against the MASKED request URL
      # (`uresp['location'] = urljoin(masked_url, uresp['location'])`), so a
      # relative Location is reported absolute.
      if location = headers["Location"]?
        result.extra["location"] = JSON::Any.new(urljoin(base_url, location))
      end

      # uri.py only materializes `content` when return_content asked for
      # it (exit_json/content= kwarg); a JSON content-type alone only
      # fills `json` (live-verified vs 2.21.6: a return_content: false
      # application/json result has json and NO content).
      if true?(@params["return_content"]?)
        result.extra["content"] = JSON::Any.new(body)
      end

      # uri.py's maybe_json comes from parse_content_type: get_content_type
      # is LOWERCASED and a "+json"/"+javascript" structured suffix counts
      # (RFC 6839), so Application/JSON and application/vnd.api+json both
      # fill `json` (live-verified vs 2.21.6).
      if maybe_json
        begin
          result.extra["json"] = JSON.parse(body)
        rescue
        end
      end
    end

    # uri.py's maybe_json: parse_content_type(r) lowercased, split at the
    # first comma (multiple Content-Type headers), then at ';' - whose
    # main/sub types decide json/javascript, with a '+' suffix checked on
    # its own (application/vnd.api+json). A missing header means email's
    # default text/plain, which is never json.
    private def json_content_type?(headers : HTTP::Headers) : Bool
      raw = headers["Content-Type"]? || return false
      content_type = raw.split(',').first.split(';').first.strip.downcase
      _, _, sub_type = content_type.partition('/')
      return false if sub_type.empty?
      maybe = if suffix = sub_type.index('+')
                sub_type[(suffix + 1)..]
              else
                sub_type
              end
      maybe.in?("json", "javascript")
    end

    # Python's urllib.parse.urljoin for the Location header (see
    # #apply_response_extras); URI#resolve is the same RFC 3986 join, and a
    # base it cannot parse leaves the header untouched rather than failing
    # the task.
    private def urljoin(base : String, reference : String) : String
      URI.parse(base).resolve(reference).to_s
    rescue
      reference
    end

    # The 5th element of #request's return tuple is the FINAL (post-redirect)
    # URL - Ansible's own `uri:` result `url` field is this final URL, not the
    # originally-requested one (verified live against ansible-core
    # 2.19.12: `uri: {url: .../releases/latest}`'s own result.url comes
    # back as `.../releases/tag/2.42.0`, the actual GitHub redirect
    # target). Found via tigattack.mergerfs's own idiom -
    # `mergerfs_github_release_page['url'].split('/')[-1]` to extract
    # the real version tag from the redirect target - which this
    # engine's own previous behavior (always returning the ORIGINAL
    # request url unchanged) broke silently: `.split('/')[-1]` on the
    # literal "releases/latest" URL gave the string "latest" instead of
    # a real version, producing a download URL that 404'd. The 6th
    # element is the response's reason phrase (real failure msgs embed
    # it, see #execute).
    # Splits a URL's userinfo off: {url with the userinfo removed, username,
    # password} - or nil when the netloc carries no '@'.
    private def strip_url_userinfo(url : String) : {String, String, String}?
      if (match = url.match(/\A([A-Za-z][A-Za-z0-9+.\-]*:\/\/)([^\/?#]*)(.*)\z/m))
        scheme = match[1]
        netloc = match[2]
        rest = match[3]
        at = netloc.rindex('@')
        return nil unless at
        credentials = netloc[0, at]
        host = netloc[at + 1..]
        url_username, url_password = if (colon = credentials.index(':'))
                                       {credentials[0, colon], credentials[colon + 1..]}
                                     else
                                       {credentials, ""}
                                     end
        {scheme + host + rest, url_username, url_password}
      end
    end

    # unix_socket: (uri.py's own param) - nil when absent or blank.
    private def unix_socket_path : String?
      path = @params["unix_socket"]?
      path.nil? || path.empty? ? nil : path
    end

    private def request(url : String, method : String, username : String? = nil, password : String = "", src_body : String? = nil, redirects_left : Int32 = MAX_REDIRECTS, redirected : Bool = false, last_mod_time : Time? = nil, cookie_acc : Array(Tuple(String, String))? = nil, carry_body : Bool = true) : {Int32, HTTP::Headers, String, Bool, String, String}
      uri = URI.parse(url)
      # urllib's http.client raises InvalidURL("no host given") for an
      # http(s):// URL with no host, which fetch_url reports as
      # "<urlopen error no host given>"; Crystal's HTTP::Client would instead
      # raise its own "Request URI must have host (URI is: ...)" wording
      # (live-verified vs 2.19.11, Actifio.appaware_mount issue #846).
      # unix_socket: bypasses host resolution entirely, so the URL's host
      # being absent is not an error there.
      socket_path = unix_socket_path
      if socket_path.nil? && (uri.host.nil? || uri.host.try(&.empty?)) && ["http", "https"].includes?((uri.scheme || "").downcase)
        raise Exception.new("<urlopen error no host given>")
      end
      client = begin
        build_client(uri)
      rescue ex : IO::Error
        # urls.py's UnixHTTPConnection wraps a failed socket.connect in
        # OSError("Invalid Socket File (<path>): <str(ex)>"), and http.client
        # turns that OSError into urllib's URLError - so the task reports it
        # through the "Request failed: <urlopen error ...>" branch
        # (live-verified vs 2.21.6 on a nonexistent unix_socket:).
        if sp = unix_socket_path
          raise Exception.new(unix_socket_error_text(sp, ex))
        end
        raise ex
      end
      headers, body = request_headers_and_body(src_body, redirected, last_mod_time, carry_body)

      # Basic auth. force_basic_auth: true sends the Authorization header
      # on the FIRST request (real urls.py's basic_auth_header branch);
      # the DEFAULT (false) is Ansible's two-step flow: an
      # unauthenticated first request, then - only on a 401 challenge -
      # one retry WITH the header (urllib's HTTPBasicAuthHandler). The
      # Digest half of Ansible's handler pair is deferred, so a
      # Digest-only endpoint gets our Basic attempt rejected instead of
      # a proper MD5 response.
      forced = true?(@params["force_basic_auth"]?)
      if username && forced
        headers["Authorization"] = basic_auth_header(username, password)
      end

      response = begin
        first = client.exec_compat(method, uri.request_target, headers: headers, body: body)

        if username && !forced && first.status_code == 401
          auth_headers = headers.dup
          auth_headers["Authorization"] = basic_auth_header(username, password)
          client.exec_compat(method, uri.request_target, headers: auth_headers, body: body)
        else
          first
        end
      rescue ex : Socket::ConnectError
        # this hop is the one that failed, so its URL is the one to re-probe
        raise Exception.new(PluginHelpers::SocketConnect.urlopen_error_text(uri, ex) || ex.message)
      rescue ex : Socket::Addrinfo::Error
        # getaddrinfo never got to a socket: urllib's URLError carries the
        # gaierror's own text, "<urlopen error [Errno -2] Name or service
        # not known>" (live-verified vs 2.19.11, issue #399) - Crystal's
        # wording is its own and must not reach the message.
        raise Exception.new(PluginHelpers::SocketConnect.urlopen_dns_error_text(ex) || ex.message)
      rescue ex : IO::TimeoutError
        # urllib wraps a connect timeout in URLError, so Ansible reports
        # "Request failed: <urlopen error timed out>" (live-verified vs
        # 2.19: a uri task against a blackhole IP with timeout: 2). A
        # timeout later in the exchange escapes urllib as the raw
        # socket.timeout, which fetch_url's OSError branch words
        # "Connection failure: timed out" ("The read operation timed out"
        # over TLS) - live-verified vs 2.21.6 against a server that accepts
        # and then answers nothing.
        raise Exception.new("<urlopen error timed out>") if ex.message == "Connect timed out"
        raise ReadTimeoutError.new(PluginHelpers::FetchUrlFailure.timeout_info_msg(uri.scheme || "", connected: true))
      end

      cookie_acc.try(&.concat(response_cookies(response.headers)))

      # Same redirect rule as fetch_url: follow any 3xx whose Location is
      # present and non-empty; otherwise report the status itself (issue #656).
      if response.status.redirection? &&
         (location = response.headers["Location"]?) && !location.empty? && should_follow_redirect?(method)
        if redirects_left <= 0
          raise RedirectLoopError.new(response.status_code, http_reason(response.status_code, response.status_message || ""), response.headers, response.body)
        end
        # urls.py's redirect_request keeps the payload (and its
        # Content-Type) only for 307/308; every other redirect re-requests
        # without data and filters content-type/content-length/
        # transfer-encoding out, so a 302 on a POST turns into a bodyless GET
        # (live-verified vs 2.21.6 against a server echoing Content-Length).
        keep_body = response.status_code == 307 || response.status_code == 308
        return request(resolve_redirect(uri, location), redirect_method(method, response.status_code), username, password, src_body, redirects_left - 1, true, last_mod_time, cookie_acc, keep_body)
      end

      # decompress: (uri.py's own param, default true) gates urls.py's
      # GzipDecodedReader, which it installs only on the object urlopen
      # RETURNED - a 2xx response. An HTTPError (any other status, even one
      # the task lists in status_code) is caught by fetch_url before that
      # wrapping, so its body stays compressed (live-verified vs 2.21.6:
      # an error status carrying gzip makes real fail on the strict-UTF8
      # deserialize of the compressed bytes). The headers reach the result
      # as received either way, so Content-Length keeps the COMPRESSED
      # length while the body is decoded (also live-verified: a 14-byte body
      # reports content_length 34).
      body = response.body
      if true?(@params["decompress"]?, default: true) &&
         response.status_code >= 200 && response.status_code < 300 &&
         response.headers["Content-Encoding"]?.try(&.downcase) == "gzip"
        body = Compress::Gzip::Reader.new(IO::Memory.new(body)).gets_to_end
      end

      {response.status_code, response.headers, body, redirected, url, response.status_message || ""}
    ensure
      client.try(&.close)
    end

    # urls.py's UnixHTTPConnection.connect: OSError("Invalid Socket File
    # (<path>): <str(ex)>") where str(ex) is Python's OSError text.
    private def unix_socket_error_text(socket_path : String, ex : IO::Error) : String
      reason = if errno = ex.os_error.as?(Errno)
                 PluginHelpers::SocketConnect.python_error_text(errno)
               else
                 ex.message.to_s
               end
      "<urlopen error Invalid Socket File (#{socket_path}): #{reason}>"
    rescue
      "<urlopen error Invalid Socket File (#{socket_path}): #{ex.message}>"
    end

    # The name/value pairs of every Set-Cookie header of one response, in
    # header order - the cookie text before the first ';' is "name=value".
    # Values are kept byte-raw like Ansible's cookiejar (a quoted value stays
    # quoted in both cookies and cookies_string, live-verified vs 2.19.11);
    # header lines without a '=' (or an empty name) are skipped.
    private def response_cookies(headers : HTTP::Headers) : Array(Tuple(String, String))
      cookie_values = [] of String
      headers.each do |name, values|
        cookie_values.concat(values) if name.downcase == "set-cookie"
      end
      cookie_values.compact_map do |header_value|
        pair = header_value.split(';', 2)[0]
        eq = pair.index('=')
        next if eq.nil? || eq == 0
        name = pair[0...eq].strip
        next if name.empty?
        {name, pair[(eq + 1)..].strip}
      end
    end

    private def basic_auth_header(username : String, password : String) : String
      "Basic " + Base64.strict_encode("#{username}:#{password}")
    end

    # Real failure msgs embed the reason phrase (urllib's "HTTP Error
    # 404: Not Found"); fall back to the status-code's own description
    # when the server sent a bare status line.
    private def http_reason(status : Int32, reason : String) : String
      reason.empty? ? (HTTP::Status.new(status).description || "") : reason
    end

    private def should_follow_redirect?(method : String) : Bool
      case @params["follow_redirects"]? || "safe"
      when "none", "no" then false
      when "safe"       then method == "GET" || method == "HEAD"
      else                   true
      end
    end

    # A 303 (or a 301/302 responding to POST) downgrades the redirected
    # request to GET, matching both Ansible's underlying urllib
    # behavior and every browser's - a plain re-request of the same method
    # against a redirect target is not what a 303 means.
    private def redirect_method(method : String, status_code : Int32) : String
      # urls.py's redirect_request: a 303 (and a 301/302 answering POST)
      # downgrades to GET, but a HEAD stays HEAD on every redirect - it is
      # already the bodyless read the 303 asks for (live-verified vs 2.21.6:
      # a HEAD through a 303 still lands on a HEAD, with an empty content).
      return method if method == "HEAD"

      (status_code == 303 || ((status_code == 301 || status_code == 302) && method == "POST")) ? "GET" : method
    end

    # Ansible's check_type_int conversion (Decimal(value), integral required):
    # a spec-valid int-typed option that is not a plain integer spelling
    # ("1.0") still converts to its truncated int instead of crashing the
    # plugin's own strict parse. A YAML boolean member demotes to
    # "true"/"false" wire text and Ansible keeps it a Python bool - an int
    # subclass (True == 1) - so it converts too.
    private def decimal_int(raw : String) : Int32
      return 1 if raw == "true" || raw == "True"
      return 0 if raw == "false" || raw == "False"
      BigDecimal.new(raw).to_i
    rescue
      raw.to_i
    end

    # Real uri.py's three pre-request failures (see URLPreflight) reach
    # the task with two different shapes, live-verified against
    # ansible-core 2.19.11:
    #
    #   * MissingLibrary - fetch_url's `except MissingModuleError` handler
    #     is a bare fail_json(msg=...): {changed: false, msg} alone, no
    #     url/status/elapsed.
    #   * UnknownUrlType - the ValueError from urllib's Request(url),
    #     re-raised the same way with info = {url, status: -1}.
    #   * ConnectionFailure - the OSError became info['msg'] with
    #     status -1, so the request DID run uri.py's own
    #     "Status code was %s and not %s: %s" formatting, on top of the
    #     redirected/elapsed/changed keys its resp always carries.
    private def preflight_failure_result(failure : PluginHelpers::URLPreflight::Failure, url : String, status_codes : Array(Int32)) : PluginResult
      case failure.kind
      when PluginHelpers::URLPreflight::Kind::MissingLibrary
        PluginResult.new(changed: false, failed: true, msg: failure.msg)
      when PluginHelpers::URLPreflight::Kind::UnknownUrlType
        PluginResult.new(changed: false, failed: true, msg: failure.msg, url: url, status: -1)
      else
        failed_request_result("Status code was -1 and not #{status_codes}: #{failure.msg}", url)
      end
    end

    # A uri failure that went through uri.py's own resp assembly (a
    # request that ran and came back with status -1): status, url,
    # redirected: false, elapsed: 0, plus content: "" when return_content
    # asked for the body.
    #
    # Key order is Ansible's fail_json kwargs order (live-verified vs
    # 2.19.11 via `{{ r | to_json }}` on a connection-refused failure):
    # redirected, url, status, elapsed, changed, failed, msg, exception.
    # msg/failed/exception are the executor/backfill keys to_json adds -
    # Ansible's fail_json binds msg to its named parameter (moving it after
    # the failed flag it appends) and _return_formatted trails exception
    # last. With return_content: true real calls
    # fail_json(content=..., **uresp), so content leads the whole dict.
    private def failed_request_result(msg : String, url : String, start : Time::Instant? = nil) : PluginResult
      elapsed = start ? (Time.instant - start).total_seconds.to_i : 0
      with_content = true?(@params["return_content"]?)
      result = PluginResult.new(changed: false, failed: true, msg: msg, url: url, status: -1, elapsed: elapsed, redirected: false)
      order = [] of String
      order << "content" if with_content
      order += ["redirected", "url", "status", "elapsed", "changed", "failed", "msg", "exception"]
      result.key_order = order
      result.extra["content"] = JSON::Any.new("") if with_content
      result
    end

    # fetch_url's info['msg'] for an exception that escaped `request`:
    # urls.py's socket-abort branches word the whole message themselves
    # ("Connection failure: <str(ex)>"), while everything `request` raises
    # on its own is urllib's URLError text and needs its "Request failed: "
    # wrapper. Both wordings live in FetchUrlFailure/the caller, so no
    # Crystal exception text can leak into the result.
    private def fetch_url_msg(ex : Exception) : String
      # A post-connect timeout is the OSError branch worded in #request.
      return ex.message.to_s if ex.is_a?(ReadTimeoutError)

      PluginHelpers::FetchUrlFailure.info_msg(ex) || "Request failed: #{ex.message}"
    end

    # The no_log values of this module's params - uri.py's
    # module.no_log_values, which url_argument_spec feeds from url_password
    # (no_log=True); an empty or absent password contributes nothing
    # (`if no_log_object:` in parameters.py's _list_no_log_values).
    private def no_log_secrets : Array(String)
      secrets = %w[url_password password].compact_map { |name| @params[name]? }
      secrets.reject!(&.empty?)
      secrets.uniq
    end

    # uri.py applies sanitize_keys(uresp, no_log_values, NO_MODIFY_KEYS)
    # before exiting, then AnsibleModule._return_formatted runs
    # remove_values(kwargs, no_log_values): the first RENAMES keys (leaving
    # values alone), the second rewrites every string/int/float VALUE
    # (recursively) while keys stay put and bools/None are preserved (2.21
    # grafts them back untouched). Both are needed for byte parity: with
    # url_password: a, real registers "st********tus", a masked url, a
    # sentinel for the json key "a" and a sanitized content string.
    private def sanitize_no_log!(result : PluginResult, msg : String, secrets : Array(String)) : String
      sanitized = {} of String => JSON::Any
      result.extra.each do |key, value|
        new_key = NO_MODIFY_KEYS.includes?(key) || key.starts_with?("_ansible") ? key : redact_no_log(key, secrets)
        sanitized[new_key] = remove_no_log_values(sanitize_no_log_keys(value, secrets), secrets)
      end
      result.extra = sanitized
      if order = result.key_order
        result.key_order = order.map do |name|
          NO_MODIFY_KEYS.includes?(name) || name.starts_with?("_ansible") ? name : redact_no_log(name, secrets)
        end
      end
      remove_no_log_values(JSON::Any.new(msg), secrets).as_s
    end

    # parameters.py's _sanitize_keys_conditions: mapping keys are renamed
    # (ignore_keys/_ansible exempt), everything else is left for
    # #remove_no_log_values.
    private def sanitize_no_log_keys(value : JSON::Any, secrets : Array(String)) : JSON::Any
      case raw = value.raw
      when Hash(String, JSON::Any)
        renamed = {} of String => JSON::Any
        raw.each do |key, item|
          new_key = NO_MODIFY_KEYS.includes?(key) || key.starts_with?("_ansible") ? key : redact_no_log(key, secrets)
          renamed[new_key] = sanitize_no_log_keys(item, secrets)
        end
        JSON::Any.new(renamed)
      when Array(JSON::Any)
        JSON::Any.new(raw.map { |item| sanitize_no_log_keys(item, secrets) })
      else
        value
      end
    end

    # parameters.py's _remove_values_conditions: a string exactly equal to a
    # secret becomes the sentinel, every other string has each secret
    # replaced with eight stars; an int/float becomes the sentinel when its
    # str() form contains a secret, and bools/None always survive intact.
    private def remove_no_log_values(value : JSON::Any, secrets : Array(String)) : JSON::Any
      case raw = value.raw
      when String
        JSON::Any.new(redact_no_log(raw, secrets))
      when Bool, Nil
        value
      when Int64, Int32, Float64
        stringy = raw.to_s
        secrets.any? { |secret| stringy.includes?(secret) } ? JSON::Any.new(NO_LOG_SENTINEL) : value
      when Array(JSON::Any)
        JSON::Any.new(raw.map { |item| remove_no_log_values(item, secrets) })
      when Hash(String, JSON::Any)
        values = {} of String => JSON::Any
        raw.each { |key, item| values[key] = remove_no_log_values(item, secrets) }
        JSON::Any.new(values)
      else
        value
      end
    end

    # _remove_values_conditions' string half (also reused for key names).
    private def redact_no_log(text : String, secrets : Array(String)) : String
      return NO_LOG_SENTINEL if secrets.includes?(text)
      secrets.each { |secret| text = text.gsub(secret, NO_LOG_REDACTION) }
      text
    end

    # ciphers: real uri types it as a LIST of cipher names joined with ":"
    # (module doc: "all ciphers are joined in order with C(:)"). A templated
    # list arrives as JSON array text and a literal YAML list comma-joined
    # (see #list_param_values); a plain string is check_type_list's
    # comma-split before the join, so a single OpenSSL cipher-list string
    # passes through untouched.
    private def tls_ciphers : String?
      raw = @params["ciphers"]? || return nil
      list = list_param_values(raw)
      list.empty? ? nil : list.join(":")
    end

    # A list-typed option's wire value: a templated list arrives as its JSON
    # array text while a literal YAML list is comma-joined by the parser
    # (the parser's generic list branch, playbook_parser/module_params.cr), which is also exactly what
    # Ansible's check_type_list does to a STRING - split on "," (no trim).
    private def list_param_values(raw : String) : Array(String)
      if raw.lstrip.starts_with?('[')
        Array(String).from_json(raw)
      else
        raw.split(',')
      end
    rescue
      raw.split(',')
    end

    private def body_format? : String
      (@params["body_format"]? || "raw").downcase
    end

    # The Python type name Ansible puts in its "cannot be type X"
    # multipart messages, or nil when body: IS a mapping (the only shape
    # that gets past the check). Live-verified against ansible-core
    # 2.19.11 for NoneType/bool/str/int/float/list - the UNTAGGED
    # wording, since the module receives the task args untouched (the
    # action plugin's _AnsibleTagged* wording lives in
    # ArgspecValidator, which is where that check runs).
    #
    # Known residue: a string body whose own text happens to be valid JSON
    # (`body: "5"`) reaches a plugin indistinguishable from the number 5.
    private def non_mapping_body_type_name : String?
      # A marked non-string YAML literal keeps its native type through
      # BasePlugin (non_string_param / non_string_member_list), which is
      # what decides bool/int/float/list here.
      if native = non_string_param("body")
        return python_type_name(native.raw)
      end
      return "list" if non_string_member_list("body")

      raw = @params["body"]?
      return "NoneType" unless raw

      parsed = begin
        JSON.parse(raw).raw
      rescue
        nil
      end
      return "str" if parsed.nil?
      python_type_name(parsed)
    end

    # Python class name for a JSON-decoded value. A JSON object is a
    # Mapping - the one shape that gets past the check - and falls out of
    # the case as this method's nil.
    private def python_type_name(value : JSON::Any::Type) : String?
      case value
      when Bool    then "bool"
      when Int64   then "int"
      when Float64 then "float"
      when String  then "str"
      when Array   then "list"
      end
    end

    private def build_client(uri : URI) : HTTP::Client
      # unix_socket: Ansible connects to that socket and ignores the URL's
      # host for resolution (it is only the Host header), so a URL like
      # http://docker/version never hits DNS.
      socket_path = unix_socket_path
      context = if uri.scheme.try(&.downcase) == "https" && socket_path.nil?
                  TLSBackend.configure(
                    TLSBackend.new_context,
                    verify_tls: true?(@params["validate_certs"]?, default: true),
                    ca_path: @params["ca_path"]?,
                    client_cert: @params["client_cert"]?,
                    client_key: @params["client_key"]?,
                    ciphers: tls_ciphers,
                  )
                end
      client = if sp = socket_path
                 HTTP::Client.new(UNIXSocket.new(sp), uri.host || "localhost")
               else
                 HTTP::Client.new(uri, tls: context)
               end

      timeout = decimal_int((@params["timeout"]? || DEFAULT_TIMEOUT_SECONDS.to_s)).seconds
      client.connect_timeout = timeout
      client.read_timeout = timeout

      # urllib's http.client neither offers compression nor inflates behind
      # the caller's back: it always sends `Accept-Encoding: identity`
      # (putrequest's default) and urls.py decodes a gzip body itself,
      # leaving the response headers exactly as received. Crystal's client
      # instead defaults to offering gzip/deflate and, when it inflates,
      # DELETES Content-Encoding and Content-Length from the headers - so a
      # compressed response lost the `content_length` and `content_encoding`
      # fields real reports (issue #1863: drew1kun.dnscrypt's GitHub API
      # probe, where GitHub gzipped the 404 for krikri only). Negotiation
      # and inflation are done explicitly here instead.
      client.compress = false

      client
    end

    private def request_headers_and_body(src_body : String? = nil, redirected : Bool = false, last_mod_time : Time? = nil, carry_body : Bool = true) : {HTTP::Headers, String?}
      headers = HTTP::Headers.new
      # real urls.py's default user agent (http_agent: overrides it).
      headers["User-Agent"] = @params["http_agent"]? || "ansible-httpget"

      # urllib's AbstractHTTPHandler.do_open always sends 'Connection:
      # close', so servers answer "connection": "close" in the result;
      # without it Crystal's client leaves HTTP/1.1 keep-alive in play and
      # the echoed header reads "keep-alive". Set before the user-headers
      # merge so an explicit Connection header still wins.
      headers["Connection"] = "close"

      # force: real urls.py's open() sends 'cache-control: no-cache' to
      # bypass any caching layer between here and the server.
      headers["Cache-Control"] = "no-cache" if true?(@params["force"]?)

      # last_mod_time -> If-Modified-Since: real urls.py's if/elif -
      # force: takes the cache-control branch and no conditional-get
      # header is sent; otherwise the dest file's mtime formatted as an
      # HTTP-date in GMT (urls.py's rfc2822_date_string(timetuple,
      # 'GMT'), e.g. "Fri, 09 Nov 2001 01:08:47 GMT"). Set BEFORE the
      # user-headers merge below so a user-supplied If-Modified-Since
      # wins, matching urls.py's add_header ordering.
      if last_mod_time && !true?(@params["force"]?) && !headers.has_key?("If-Modified-Since")
        headers["If-Modified-Since"] = Time::Format::HTTP_DATE.format(last_mod_time)
      end

      # urllib's http.client always sends `Accept-Encoding: identity`
      # (putrequest), whatever decompress: says - decompress only gates
      # urls.py's own gzip decoding of the body, never the request. So a
      # compressing server answers with the identity bytes real sees, and
      # the response keeps its Content-Length header. A user-supplied
      # Accept-Encoding wins, matching real header-override order.
      headers["Accept-Encoding"] = "identity" unless headers.has_key?("Accept-Encoding")

      user_headers.each { |key, value| headers[key] = value }

      # Runs AFTER the user-headers merge so user-supplied headers are
      # subject to the filter too.
      if redirected
        unredirected_headers.each { |header_name| headers.delete(header_name) }
      end

      # A redirect other than 307/308 carries no payload (urls.py's
      # redirect_request sets data=None and filters content-type out), so
      # neither the body nor the body_format Content-Type may be re-added.
      headers.delete("Content-Type") unless carry_body
      body = carry_body ? (src_body || @params["body"]?) : nil
      body_format = @params["body_format"]? || "raw"

      case body_format
      when "json"
        headers["Content-Type"] = "application/json" if carry_body && !headers.has_key?("Content-Type")
        # uri.py json.dumps's any NON-str body and takes a str verbatim
        # ("Encode the body unless its a string, then assume it is
        # pre-formatted JSON"), so a mapping/list body is re-serialized
        # from the native container the executor marked, never from the
        # compact JSON text the strings-only wire carries (issue #1489).
        body = json_body_wire(body, src_body)
      when "form-urlencoded"
        headers["Content-Type"] = "application/x-www-form-urlencoded" if carry_body && !headers.has_key?("Content-Type")
        # form_urlencoded returns a str body untouched; only a container
        # (marked by the executor/parser, see BasePlugin#non_string_param)
        # goes through kv_list. A literal "[[\"a\", \"b\"]]" STRING is
        # sent verbatim by real, so the marker is what decides.
        body = form_encode(body) if body && non_string_param("body")
      end

      {headers, body}
    end

    # Real uri types headers: as a dict, so a plain STRING goes through
    # Ansible's check_type_dict (validation.py) before the module body: a
    # "{"-leading string is JSON (then Python's literal_eval), a string with
    # "=" is comma/space-separated key=value fields (quote- and
    # escape-aware, split on the FIRST "="), and anything else fails
    # validation - which the controller-side ArgspecValidator already
    # rejects, so only the two converting shapes reach this plugin. The
    # previous JSON-only parse crashed the request with a JSON lexer error
    # ("Unexpected char 'X' at line 1") where real sends the header
    # (live-verified vs 2.21.6: `headers: "X-Test=v1"`).
    private def user_headers : Hash(String, String)
      raw = @params["headers"]? || return {} of String => String
      parsed = JSON.parse(raw) rescue nil
      if dict = parsed.try(&.as_h?)
        return dict.to_h { |key, value| {key, value.as_s? || value.to_s} }
      end
      # A JSON-parsable string is still a plain Python str to Ansible, so it
      # falls through to the string branches below; any other JSON type was
      # already refused by the argspec validator.
      if raw.starts_with?('{')
        if dict = PythonLiteral.dict_json(raw).try(&.as_h?)
          return dict.to_h { |key, value| {key, value.as_s? || value.to_s} }
        end
        return {} of String => String
      end
      return kv_header_dict(raw) if raw.includes?('=')
      {} of String => String
    end

    # check_type_dict's key=value fields: split on commas/spaces outside
    # quotes, honouring a backslash escape, then split each field on its
    # first "=".
    private def kv_header_dict(raw : String) : Hash(String, String)
      fields = [] of String
      buffer = ""
      in_quote = nil
      in_escape = false
      raw.strip.each_char do |char|
        if in_escape
          buffer += char
          in_escape = false
        elsif char == '\\'
          in_escape = true
        elsif in_quote.nil? && (char == '\'' || char == '"')
          in_quote = char
        elsif in_quote == char
          in_quote = nil
        elsif in_quote.nil? && (char == ',' || char == ' ')
          fields << buffer unless buffer.empty?
          buffer = ""
        else
          buffer += char
        end
      end
      fields << buffer unless buffer.empty?
      headers = {} of String => String
      fields.each do |field|
        key, _, value = field.partition('=')
        headers[key] = value
      end
      headers
    end

    # `body:` for form-urlencoded arrives as a JSON object (a YAML dict is
    # JSON-encoded by the playbook parser before any plugin sees it) -
    # re-encoded here as real application/x-www-form-urlencoded pairs
    # rather than passed through as literal JSON text.
    private def form_encode(body : String) : String
      parsed = JSON.parse(body)
      pairs = [] of {String, String}
      case raw = parsed.raw
      when Hash(String, JSON::Any)
        # uri.py's kv_list turns a Mapping into its items; a Sequence value
        # then contributes one pair per member (urlencode's doseq), so
        # `body: {a: [1, 2]}` is "a=1&a=2" and `a: null` is dropped.
        raw.each { |key, value| append_form_pairs(pairs, key, value) }
      when Array(JSON::Any)
        # A Sequence is a list of (key, value) pairs - uri.py's documented
        # "list of tuples" form, which it unpacks two at a time.
        raw.each do |entry|
          pair = entry.as_a?
          return body unless pair && pair.size == 2
          append_form_pairs(pairs, form_scalar(pair[0]), pair[1])
        end
      else
        return body
      end
      pairs.map { |(key, value)| "#{URI.encode_www_form(key)}=#{URI.encode_www_form(value)}" }.join("&")
    rescue
      body
    end

    private def append_form_pairs(pairs : Array({String, String}), key : String, value : JSON::Any) : Nil
      case raw = value.raw
      when Array(JSON::Any)
        raw.each { |member| pairs << {key, form_scalar(member)} unless member.raw.nil? }
      when Hash(String, JSON::Any)
        # A Mapping value is not wrapped in a list by form_urlencoded, so
        # its iteration yields the dict's KEYS as the values.
        raw.each_key { |member_key| pairs << {key, member_key} }
      when Nil
        # None members are dropped by form_urlencoded.
      else
        pairs << {key, form_scalar(value)}
      end
    end

    # Python's to_text() of one JSON scalar, which is what form_urlencoded
    # feeds urlencode: bools spell True/False, not true/false.
    private def form_scalar(value : JSON::Any) : String
      case raw = value.raw
      when Bool   then raw ? "True" : "False"
      when String then raw
      when Nil    then ""
      else             raw.to_s
      end
    end

    # json.dumps' own wire form for uri.py's `body_format: json`: json
    # separators (", "/": "), ensure_ascii escaping and Python's native
    # scalar spellings - what a non-str body becomes in ansible. A str
    # body (src: included) is pre-formatted JSON and goes out untouched,
    # which is exactly why the parser keeps the container provenance
    # (see NON_STRING_PARAM_PREFIX) instead of re-parsing the wire text.
    private def json_body_wire(body : String?, src_body : String?) : String?
      return body if src_body
      # An explicit null body is not a str either, so uri.py json.dumps's
      # it to the four-character "null" (live-verified vs 2.21.6).
      return "null" if explicit_null_param?("body")
      native = non_string_param("body") || return body
      Krikri::PyDump.json(native)
    end

    private def resolve_redirect(base : URI, location : String) : String
      URI.parse(location).absolute? ? location : base.resolve(location).to_s
    end

    private def unredirected_headers : Array(String)
      raw = @params["unredirected_headers"]?
      return [] of String unless raw
      # urls.py lowercases each name; the comparison against a request header
      # is case-insensitive, so a literal YAML list (comma-joined on the
      # wire) has to be split here or none of it would ever match.
      list_param_values(raw).map(&.downcase)
    end

    # Real uri.py's get_response_filename fallback chain for a
    # directory-shaped dest: (live-verified the Content-Disposition
    # leg): filename param (basename only), else the URL's unquoted
    # basename, else "index.html".
    private def response_filename(headers : HTTP::Headers, final_url : String) : String
      if disp = headers["Content-Disposition"]?
        if match = disp.match(/filename\s*=\s*"?([^";]+)"?/i)
          return File.basename(match[1])
        end
      end

      path = URI.parse(final_url).path
      base = path.rstrip("/")
      return "index.html" if base.empty?
      URI.decode(File.basename(base))
    rescue
      "index.html"
    end

    # The file-common result keys Ansible's add_file_common_args
    # merge into every dest: result (live-verified shape: mode "0644"-
    # style zero-padded octal string, owner/group login names, uid/gid,
    # size, state "file").
    private def apply_dest_file_keys(result : PluginResult, dest : String) : Nil
      info = File.info?(dest)
      return unless info

      result.extra["state"] = JSON::Any.new("file")
      result.extra["size"] = JSON::Any.new(info.size.to_i64)
      result.extra["mode"] = JSON::Any.new("0#{(info.permissions.value & 0o7777).to_s(8)}")
      result.extra["uid"] = JSON::Any.new(info.owner_id.to_i64)
      result.extra["gid"] = JSON::Any.new(info.group_id.to_i64)
      if owner = System::User.find_by?(id: info.owner_id.to_s)
        result.extra["owner"] = JSON::Any.new(owner.username)
      end
      if group = System::Group.find_by?(id: info.group_id.to_s)
        result.extra["group"] = JSON::Any.new(group.name)
      end
    end

    # dest:'s mode:/owner:/group: file-common args, mirroring
    # copy.cr's proven apply_file_attributes (octal-or-symbolic mode
    # split, native chown via System::User/Group lookups, best-effort
    # on permission failures). Attributes (chattr) and the SELinux
    # context params are accepted silently, like they are pre-pass.
    # (copy.cr's copy also reports whether anything changed; here
    # execute: ignores the result, so the before/after stat pair is
    # not needed.)
    private def apply_file_attributes(path : String) : Nil
      if mode = @params["mode"]?
        begin
          if numeric = PluginHelpers::FileAttrs.parse_mode(mode)
            File.chmod(path, numeric)
          else
            Process.run("chmod", [mode, path], output: Process::Redirect::Close, error: Process::Redirect::Close)
          end
        rescue File::Error
          # Mode setting failed, continue anyway
        end
      end

      uid = -1_i64
      gid = -1_i64

      # A present owner:/group: value (explicit empty string included)
      # is always resolved - and an unresolvable name fails the task
      # like Ansible's basic.py (round900811 kilip.chezmoi) -
      # instead of the old `&&`-short-circuit that silently skipped the
      # chown whenever the lookup came back empty.
      if owner = @params["owner"]?
        uid = resolve_owner_uid(owner)
      end

      if group = @params["group"]?
        gid = resolve_group_gid(group)
      end

      File.chown(path, uid: uid, gid: gid) if uid != -1 || gid != -1
    rescue File::Error
      # A chown/chmod failure (e.g. not running as root/owner) shouldn't
      # fail the whole task - matches copy.cr/file.cr's own rescue.
      nil
    end
  end
end

input = STDIN.gets_to_end
config = JSON.parse(input)
plugin = Krikri::UriPlugin.new(config)
plugin.run
