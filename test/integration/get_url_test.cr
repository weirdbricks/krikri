require "../minitest_helper"
require "../../src/krikri/plugin_helpers/http_download"
require "http/server"
require "openssl/digest"
require "base64"
require "compress/gzip"
require "file_utils"
require "socket"

# A tiny local HTTP server (Crystal stdlib HTTP::Server, no python3
# dependency) serving fixed content + a redirect, started once for the
# whole file rather than per-example.
FILE_CONTENT  = "hello from get_url spec\n"
FILE_CHECKSUM = begin
  digest = OpenSSL::Digest.new("SHA256")
  digest.update(FILE_CONTENT)
  digest.final.hexstring
end
FILE_CHECKSUM_SHA384 = begin
  digest = OpenSSL::Digest.new("SHA384")
  digest.update(FILE_CONTENT)
  digest.final.hexstring
end

# Fixed mtime the conditional-GET specs pin dest files to (seconds
# precision, like Ansible's timetuple()-based If-Modified-Since), plus its
# RFC 1123 rendering - exactly what the plugin must send.
private COND_TIME      = Time.unix(1700000000)
private COND_HTTP_DATE = Time::Format::HTTP_DATE.format(COND_TIME)

private GET_URL_TEST_SERVER = HTTP::Server.new do |context|
  case context.request.path
  when "/file.txt"
    context.response.status_code = 200
    # Content-Length set explicitly: get_url's success msg is built from
    # the response's Content-Length header ("OK (<n> bytes)"), and a
    # chunked response would read as "OK (unknown bytes)" instead.
    context.response.headers["Content-Length"] = FILE_CONTENT.bytesize.to_s
    context.response.print(FILE_CONTENT)
  when "/conditional.txt"
    # Real get_url's conditional GET partner: answers 304 when the
    # request's If-Modified-Since matches the fixture's HTTP date, 200
    # (with Last-Modified) otherwise - the shape a plain python
    # http.server shows for a static file.
    if context.request.headers["If-Modified-Since"]? == COND_HTTP_DATE
      context.response.status_code = 304
    else
      context.response.status_code = 200
      context.response.headers["Last-Modified"] = COND_HTTP_DATE
      context.response.headers["Content-Length"] = FILE_CONTENT.bytesize.to_s
      context.response.print(FILE_CONTENT)
    end
  when "/conditional-length.txt"
    # haproxy.org-shaped 304: the not-modified answer still carries the
    # resource's own non-zero Content-Length (issue #3277).
    if context.request.headers["If-Modified-Since"]? == COND_HTTP_DATE
      context.response.status_code = 304
      context.response.headers["Content-Length"] = FILE_CONTENT.bytesize.to_s
    else
      context.response.status_code = 200
      context.response.headers["Last-Modified"] = COND_HTTP_DATE
      context.response.headers["Content-Length"] = FILE_CONTENT.bytesize.to_s
      context.response.print(FILE_CONTENT)
    end
  when "/echo-condition.txt"
    # Echoes which cache-control headers the plugin actually sent:
    # "cc=<value|none>:ims=<yes|no>".
    context.response.status_code = 200
    cc = context.request.headers["Cache-Control"]? || "none"
    ims = context.request.headers["If-Modified-Since"]? ? "yes" : "no"
    body = "cc=#{cc}:ims=#{ims}"
    context.response.headers["Content-Length"] = body.bytesize.to_s
    context.response.print(body)
  when "/redirect.txt"
    context.response.status_code = 302
    context.response.headers["Location"] = "/file.txt"
  when "/loop.txt"
    # A self-redirect: urllib's loop detector refuses the 5th visit and
    # raises HTTPError(302, inf_msg + reason) (issue #2666).
    context.response.status_code = 302
    context.response.headers["Location"] = "/loop.txt"
  when "/redirect-308.txt"
    context.response.status_code = 308
    context.response.headers["Location"] = "/file.txt"
  when "/redirect-308-noloc.txt"
    # A 308 without Location is not followed on any Python version: on
    # <=3.10 the code is outside urllib's followed set (issue #737), and
    # on 3.11+ the missing newurl still raises HTTPError (issue #3104).
    context.response.status_code = 308
  when "/cookie-set-echo.txt"
    # Sets one cookie, then bounces to the echo route: proves the cookie
    # comes back on the very next hop (ansible's HTTPCookieProcessor
    # behaviour that xilonz.trellis_nixstats' auth-flow download needed).
    context.response.status_code = 302
    context.response.headers["Set-Cookie"] = "nixflow=step1; path=/"
    context.response.headers["Location"] = "/cookie-echo.txt"
  when "/cookie-flow-start.txt"
    # The issue #868 shape: an auth-flow chain that only converges once
    # the flow's own cookie travels with the hops - a cookie-less client
    # is bounced to the gate again (each redirect minting a fresh URL, so
    # python's same-URL loop detector never fires) until the redirect
    # budget dies with "too many redirects".
    context.response.status_code = 302
    context.response.headers["Set-Cookie"] = "nixflow=step1; path=/"
    context.response.headers["Location"] = "/cookie-flow-gate.txt"
  when "/cookie-flow-gate.txt"
    if context.request.headers["Cookie"]?
      context.response.status_code = 200
      context.response.headers["Content-Length"] = FILE_CONTENT.bytesize.to_s
      context.response.print(FILE_CONTENT)
    else
      context.response.status_code = 302
      context.response.headers["Location"] = "/cookie-flow-gate.txt"
    end
  when "/cookie-echo.txt"
    # Echoes the request's Cookie header verbatim ("none" when absent).
    context.response.status_code = 200
    body = context.request.headers["Cookie"]? || "none"
    context.response.headers["Content-Length"] = body.bytesize.to_s
    context.response.print(body)
  when "/cookie-host-hop.txt"
    # Sets a host-only cookie (no Domain attribute) on the request's own
    # host, then bounces to the OTHER loopback spelling: python's jar
    # scopes such a cookie to the setting host only, so the bounce must
    # carry nothing.
    host_header = context.request.headers["Host"]
    host, _, port = host_header.rpartition(':')
    other = host == "127.0.0.1" ? "localhost" : "127.0.0.1"
    context.response.status_code = 302
    context.response.headers["Set-Cookie"] = "hostonly=yes; path=/"
    context.response.headers["Location"] = "http://#{other}:#{port}/cookie-echo.txt"
  when "/sha256sums.txt"
    context.response.status_code = 200
    context.response.print("#{FILE_CHECKSUM}  file.txt\n0000000000000000000000000000000000000000000000000000000000000000  other.txt\n")
  when "/sha256sums-no-match.txt"
    context.response.status_code = 200
    context.response.print("0000000000000000000000000000000000000000000000000000000000000000  other.txt\n")
  when "/dyn/closer.cgi"
    # Stands in for apache.org/dyn/closer.cgi?action=download&...: a
    # redirect whose OWN path (/dyn/closer.cgi) has an unrelated basename,
    # pointing at the real package and naming it via Content-Disposition.
    context.response.status_code = 302
    context.response.headers["Location"] = "/pkg-1.0.tar.gz"
    context.response.headers["Content-Disposition"] = "attachment; filename=\"pkg-1.0.tar.gz\""
  when "/bare-cgi"
    # Same shape but NO Content-Disposition: the filename must then come
    # from the final (post-redirect) URL's basename.
    context.response.status_code = 302
    context.response.headers["Location"] = "/pkg-1.0.tar.gz"
  when "/pkg-1.0.tar.gz"
    context.response.status_code = 200
    context.response.print(FILE_CONTENT)
  when "/ffmpeg/"
    # Trailing-slash path shape (like the ucsdlib.ffmpeg role's
    # https://johnvansickle.com/ffmpeg/): os.path.basename("/ffmpeg/") is
    # the empty string, so a directory dest falls back to index.html.
    context.response.status_code = 200
    context.response.headers["Content-Length"] = FILE_CONTENT.bytesize.to_s
    context.response.print(FILE_CONTENT)
  when "/file.txt.sha256-bare"
    context.response.status_code = 200
    context.response.print("#{FILE_CHECKSUM}\n")
  when "/echo-headers.txt"
    if context.request.headers.has_key?("{}")
      context.response.status_code = 400
    else
      context.response.status_code = 200
      context.response.print(context.request.headers["X-Custom"]? || "no-custom-header")
    end
  when "/head-only.txt"
    # Answers 200 to HEAD but 405 to GET: pins the verb a check-mode
    # request uses - Ansible HEADs the URL under --check (get_url.py:
    # "From Ansible 2.4 when run with --check, it will do a HEAD request
    # to validate the URL"), and that HEAD is also why the staged copy
    # behind a check-mode 200 is empty.
    if context.request.method == "HEAD"
      context.response.status_code = 200
      context.response.headers["Content-Length"] = FILE_CONTENT.bytesize.to_s
      context.response.print(FILE_CONTENT)
    else
      context.response.status_code = 405
    end
  when "/auth.txt"
    if context.request.headers["Authorization"]? == "Basic " + Base64.strict_encode("u1:p1")
      context.response.status_code = 200
      context.response.print("secret-authed")
    else
      context.response.status_code = 401
      context.response.headers["WWW-Authenticate"] = "Basic realm=\"x\""
      context.response.print("denied")
    end
  when "/echo-auth.txt"
    context.response.status_code = 200
    context.response.print(context.request.headers["Authorization"]? || "no-auth-header")
  when "/redirect-auth.txt"
    context.response.status_code = 302
    context.response.headers["Location"] = "/echo-auth.txt"
  when "/gz.txt"
    body = "gzip-body-here"
    context.response.status_code = 200
    if context.request.headers["Accept-Encoding"]?.try(&.includes?("gzip"))
      context.response.headers["Content-Encoding"] = "gzip"
      io = IO::Memory.new
      Compress::Gzip::Writer.open(io, &.print(body))
      context.response.print(io.to_s)
    else
      context.response.print(body)
    end
  when "/gz-always.txt"
    # A server that ignores Accept-Encoding and gzips regardless - urls.py
    # inflates such a body when decompress is set, whether or not the
    # request asked for it.
    context.response.status_code = 200
    context.response.headers["Content-Encoding"] = "gzip"
    io = IO::Memory.new
    Compress::Gzip::Writer.open(io, &.print("gzip-body-here"))
    context.response.print(io.to_s)
  when "/content-encoding-none.txt"
    # Google Cloud Storage's own shape for a stored jar (issue #2151): the
    # Content-Encoding header repeats the stored value, and with nothing
    # stored that value is the literal string "None". urllib ignores a
    # Content-Encoding it does not know, so real ansible downloads the
    # body; Crystal's HTTP::Client instead abandons the whole response and
    # reports "Unexpected end of http response".
    context.response.status_code = 200
    context.response.headers["Content-Encoding"] = "None"
    context.response.headers["Content-Length"] = FILE_CONTENT.bytesize.to_s
    context.response.print(FILE_CONTENT)
  when "/echo-accept-encoding.txt"
    context.response.status_code = 200
    context.response.print(context.request.headers["Accept-Encoding"]? || "no-accept-encoding")
  else
    context.response.status_code = 404
  end
end
GET_URL_TEST_ADDRESS = GET_URL_TEST_SERVER.bind_unused_port
spawn { GET_URL_TEST_SERVER.listen }
Fiber.yield

private GET_URL_TEST_BASE = "http://#{GET_URL_TEST_ADDRESS}"

# A throwaway self-signed certificate (and its key) for the TLS-rejection
# specs: long-dated so the fixture never expires, and never in the host's
# trust store, so connecting through it is rejected the same way the
# real-world certificate failures these specs reproduce are.
private TLS_FIXTURE_DIR  = File.expand_path("../fixtures", __DIR__)
private SELF_SIGNED_CERT = File.join(TLS_FIXTURE_DIR, "get_url_spec_self_signed.crt")
private SELF_SIGNED_KEY  = File.join(TLS_FIXTURE_DIR, "get_url_spec_self_signed.key")

# A TLS endpoint presenting `cert`/`key` and then going quiet. Every
# connection is answered on its own fiber: a rejected download costs TWO
# handshakes - the plugin's own request plus the re-probe that recovers the
# certificate reason - and a server answering only the first would leave
# that probe failing on a connection error instead.
private def start_tls_server(cert : String = SELF_SIGNED_CERT, key : String = SELF_SIGNED_KEY) : Int32
  context = OpenSSL::SSL::Context::Server.new
  context.certificate_chain = cert
  context.private_key = key
  listener = TCPServer.new("127.0.0.1", 0)
  port = listener.local_address.port
  spawn do
    loop do
      connection = listener.accept? || break
      spawn do
        begin
          # The handshake is the whole interaction: the client aborts on
          # the certificate it was just sent.
          OpenSSL::SSL::Socket::Server.new(connection, context, sync_close: true)
        rescue
          # the client hung up mid-handshake, as these specs expect
        ensure
          connection.close rescue nil
        end
      end
    end
  end
  Fiber.yield
  port
end

# Whole-second `elapsed` from a fast local request, pinned as a small
# non-negative int rather than an exact 0: under `-p 8` the single-OS-
# thread suite juggles 8 worker fibers plus this file's own HTTP::Server
# fiber, and a request that normally answers in milliseconds can be
# scheduled past a whole-second boundary. The shape (present, int, tiny)
# is what these specs guard - the old exact-0 pins flaked on it.
private def assert_fast_elapsed(result) : Nil
  elapsed = result["elapsed"].as_i
  (elapsed >= 0).must_equal(true)
  (elapsed < 5).must_equal(true, "elapsed=#{elapsed} for a fast local request")
end

# SHA1 hexdigest of `content` - get_url.py's own comparison digest
# (module.sha1) for both the staged download and the existing dest.
def sha1_of(content : String) : String
  OpenSSL::Digest.new("SHA1").update(content).final.hexstring
end

# A stand-in for the target's Python, answering the only probe get_url's
# check-mode download makes of it (sys.version_info). Pinning the version
# through ansible_python_interpreter is what lets a spec choose the
# stdlib whose redirect behaviour real ansible's module would run under,
# independent of whatever Python the suite itself is running on.
private def fake_python_reporting_version(major : Int32, minor : Int32) : String
  path = PluginSpecHelper.tmp_path("get-url-spec-python-#{major}-#{minor}")
  FileUtils.mkdir_p(File.dirname(path))
  File.write(path, "#!/bin/sh\nprintf '#{major} #{minor}\\n'\n")
  File.chmod(path, 0o755)
  path
end

# A minimal in-process FTP server standing in for the real one the
# ovh-kernel round hit (ftp.ovh.net): USER/PASS/TYPE/PASV/RETR/QUIT is
# the whole command surface get_url's FTP path drives, so the specs
# below can cover the happy path and the 530/550 failure shapes without
# an external server. Answers every PASV with a loopback data listener,
# mirroring what the real server's passive mode does on the same host.
private def start_ftp_server(login_ok : Bool = true, serve_path : String = "/file.txt",
                             content : String = FILE_CONTENT) : Int32
  control = TCPServer.new("127.0.0.1", 0)
  port = control.local_address.port
  spawn do
    begin
      client = control.accept
      client.print("220 mini ftp ready\r\n")
      data_server : TCPServer? = nil
      while line = client.gets('\n')
        parts = line.chomp.split(" ", 2)
        command = parts[0]
        arg = parts[1]?
        case command
        when "USER"
          client.print(login_ok ? "331 Password required\r\n" : "530 Login incorrect\r\n")
        when "PASS"
          client.print("230 Login successful\r\n")
        when "TYPE"
          client.print("200 Type set to I\r\n")
        when "PASV"
          data_server = TCPServer.new("127.0.0.1", 0)
          dport = data_server.local_address.port
          client.print("227 Entering Passive Mode (127,0,0,1,#{dport // 256},#{dport % 256})\r\n")
        when "RETR"
          if arg == serve_path && (data = data_server.try(&.accept))
            client.print("150 Opening BINARY mode data connection\r\n")
            data.print(content)
            data.close
            client.print("226 Transfer complete\r\n")
          else
            data_server.try(&.accept).try(&.close)
            client.print("550 Failed to open file.\r\n")
          end
        when "QUIT"
          client.print("221 Goodbye\r\n")
          break
        else
          client.print("502 Command not implemented\r\n")
        end
      end
      client.close
    rescue
      # the plugin hung up mid-session; the spec asserts on its result
    end
    control.close
  end
  Fiber.yield
  port
end

describe "get_url plugin" do
  it "downloads a new file" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  # 2.21 masks the userinfo of the url: it echoes back (module_utils/
  # urls.py mask_url()); the download itself still uses the real
  # credentials in the URL.
  it "masks the credentials in the url it reports back (2.21)" do
    dest = File.tempname("get-url-spec")
    unname, port = GET_URL_TEST_ADDRESS.address, GET_URL_TEST_ADDRESS.port
    url = "http://user:s3cret@#{unname}:#{port}/file.txt"
    result = PluginSpecHelper.run("get_url", {"url" => url, "dest" => dest})

    result["url"].as_s.must_equal("http://****:****@#{unname}:#{port}/file.txt")
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "copies across devices when the staged file cannot be renamed onto dest (EXDEV)" do
    # /dev/shm is a separate mount from the tmp dir, so tmp_dest there forces EXDEV on rename.
    if Dir.exists?("/dev/shm")
      dest = File.tempname("get-url-spec")
      result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "tmp_dest" => "/dev/shm"})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read(dest).must_equal(FILE_CONTENT)
    end
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "keeps the dest's stat info on the failure for an unresolvable owner: (kilip.chezmoi)" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "owner" => ""})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chown failed: failed to look up user ")
    result["path"].as_s.must_equal(dest)
    result["state"].as_s.must_equal("file")
    result["uid"].as_i64.must_equal(File.info(dest).owner_id.to_i64)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "applies mode: only after owner:/group: resolve, so an unresolvable owner leaves the download mode: (kilip.chezmoi)" do
    # Ansible's set_fs_attributes_if_different runs owner, then group,
    # then mode - the unresolvable owner ("") fails the task BEFORE the
    # chmod, so the dest keeps the download's own 0644 and the failure's
    # stat block reports it. krikri used to chmod first and reported 0777
    # on both the dest and in the failure - and the executable dest then
    # made the role's follow-up command task succeed where real ansible
    # failed with "Permission denied" on the warm rerun.
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url",
      {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "mode" => "0777", "owner" => ""},
      umask: 0o022)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("chown failed: failed to look up user ")
    result["mode"].as_s.must_equal("0644")
    File.info(dest).permissions.value.to_s(8).must_equal("644")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "strips surrounding whitespace off the url before downloading, but reports the raw url" do
    # Real Ansible strips leading/trailing whitespace (including
    # newlines) off the url before requesting it - urllib rejects the
    # padded string with "unknown url type:    http" - yet keeps
    # reporting the raw, unstripped string in the result's url: field
    # (live-verified against ansible-core 2.19.11).
    dest = File.tempname("get-url-spec")
    raw_url = "   #{GET_URL_TEST_BASE}/file.txt\n\n  "
    result = PluginSpecHelper.run("get_url", {"url" => raw_url, "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
    result["url"].as_s.must_equal(raw_url)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "accepts headers: as a real dict (JSON text), not just the comma-separated string form" do
    # Real bug found benchmarking caddy_ansible.caddy_ansible: its own
    # `headers: '{{ caddy_github_headers }}'` (a real dict, `{}` by
    # default) arrives here as its JSON text ("{}") - previously always
    # split on "," then partitioned on ":" regardless of shape, turning
    # the literal text "{}" into an HTTP header literally NAMED "{}"
    # with an empty value. GitHub's real API rejected that outright
    # with 400 Bad Request; this spec's local server does the same.
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/echo-headers.txt", "dest" => dest, "headers" => "{}"})

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal("no-custom-header")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "sends a populated dict's own key/value pairs as real headers" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/echo-headers.txt", "dest" => dest, "headers" => %({"X-Custom":"hello"})})

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal("hello")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "converts a k=v string to a dict like real ansible's type='dict' check_type_dict" do
    # Real get_url types headers: as a dict; a string goes through
    # check_type_dict's key=value parsing, NOT the comma-separated
    # "key:value" split this plugin used to do.
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/echo-headers.txt", "dest" => dest, "headers" => "X-Custom=legacy-form"})

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal("legacy-form")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "converts a single-quoted Python dict literal like check_type_dict's literal_eval fallback" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/echo-headers.txt", "dest" => dest, "headers" => "{'X-Custom': 'literal-form'}"})

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal("literal-form")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "fails arg-spec conversion for a string without '=' like real ansible" do
    # Live-verified vs 2.19.11: `headers: X-Custom:legacy-form` (no "=") is
    # not parseable as a dict at all; AnsibleModule kills the task at
    # arg-spec validation with this exact message - no request is made.
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/echo-headers.txt", "dest" => dest, "headers" => "X-Custom:legacy-form"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("argument 'headers' is of type str and we were unable to convert to dict: dictionary requested, could not parse JSON or key=value")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "rejects an illegal dict key like urllib does, with the title-cased bytes repr" do
    # KAMI911.java_oracle_jdk11, issue #772: `headers:
    # Cookie:oraclelicense=accept-securebackup-cookie` converts (split on
    # the first "=") to the single key "Cookie:oraclelicense", which
    # urllib's do_open .title()-cases to "Cookie:Oraclelicense" and
    # http.client rejects before any request - status -1, no dest/elapsed
    # fields, exactly like real ansible.
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/echo-headers.txt", "dest" => dest, "headers" => "Cookie:oraclelicense=accept-securebackup-cookie"})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Invalid header name b'Cookie:Oraclelicense'")
    result["status"].as_i.must_equal(-1)
    result["url"].as_s.must_equal("#{GET_URL_TEST_BASE}/echo-headers.txt")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "verifies checksum and reports mismatch as a failure without touching dest" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "checksum" => "sha256:0000000000000000000000000000000000000000000000000000000000000000",
    })

    result["failed"].as_bool.must_equal(true)
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "treats an empty checksum: string the same as no checksum at all" do
    # Real bug found benchmarking juju4.openobserve's own "Download
    # openobserve from openobserve.ai" task: `checksum: "{{
    # openobserve_hash | default(omit) }}"` where openobserve_hash
    # DEFAULTS to "" - a real, DEFINED empty string, not undefined - for
    # this OS/arch combination, so default(omit) never fires; both
    # Ansible and krikri receive checksum: "" identically.
    # Ansible's own get_url module treats a falsy checksum the same as
    # an absent one; this previously tried to verify against the empty
    # string and failed every download with "checksum mismatch:
    # expected , got <real hash>".
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "checksum" => ""})

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "verifies a sha384 checksum correctly, not silently as sha1" do
    # Real bug found benchmarking geerlingguy.composer's own "Download
    # Composer installer." task: `checksum: "sha384:{{ ... }}"`.
    # BasePlugin#native_checksum's own algorithm case only explicitly
    # handled "md5"/"sha256" - every other algorithm (sha1, sha224,
    # sha384, sha512) silently fell through to the `else` branch (SHA1)
    # regardless of what was actually requested, always computing a
    # 40-hex-char SHA1 digest against a 96-hex-char SHA384 expected
    # value - "checksum mismatch" on a download that was genuinely
    # correct.
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "checksum" => "sha384:#{FILE_CHECKSUM_SHA384}",
    })

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "accepts a checksum rendered from a regex_search backref list (brackets stripped like Ansible)" do
    # Issue #858, SweBarre.opkssh's "Download opkssh" task: Ansible's
    # regex_search(pattern, '\\1') returns a ONE-ELEMENT LIST, and
    # embedding that list in the checksum string renders Python's list
    # repr, so the module receives checksum: "sha256:['<hash>']". Real
    # get_url strips every non-word character out of the value
    # (get_url.py's `re.sub(r'\W+', '', checksum).lower()`) before
    # comparing, so the download succeeds; krikri used to compare
    # against the bracketed repr verbatim and failed every run.
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "checksum" => "sha256:['#{FILE_CHECKSUM}']",
    })

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)

    # The same strip feeds the mismatch message: real reports the
    # STRIPPED checksum in "did not match %s", not the raw repr.
    wrong = "e" * 64
    mismatch = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => "#{dest}.2", "checksum" => "sha256:['#{wrong}']",
    })
    mismatch["msg"].as_s.must_equal("The checksum for #{mismatch["src"].as_s} did not match #{wrong}; it was #{FILE_CHECKSUM}.")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
    File.delete("#{dest}.2") if dest && File.exists?("#{dest}.2")
  end

  it "rejects a checksum whose stripped value is not a hexdigest, like Ansible's format check" do
    # get_url.py's `int(checksum, 16)` check after the \W strip: anything
    # left that is not a hexdigest fails up front with "The checksum
    # format is invalid" (no download attempted), carrying the module's
    # initial result dict shape. Live-verified against ansible-core
    # 2.19.11 with checksum: "sha256:[zz]".
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "checksum" => "sha256:[zz]",
    })

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("The checksum format is invalid")
    result["checksum_dest"]?.must_be_nil
    result["checksum_src"]?.must_be_nil
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "is idempotent when dest exists and checksum matches" do
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "checksum" => "sha256:#{FILE_CHECKSUM}",
    })

    result["changed"].as_bool.must_equal(false)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  # get_url.py runs set_fs_attributes_if_different on the checksum-match
  # skip path even in check mode: it compares owner/group/mode/attributes
  # without applying, so a stale attribute still flips changed to true
  # (msg "file already exists but file attributes changed") - krikri used
  # to skip the probe entirely under --check and report a plain ok.
  it "reports a pending attribute change in check mode without touching dest" do
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)
    File.chmod(dest, 0o644)

    result = PluginSpecHelper.run("get_url", {
      "url"                 => "#{GET_URL_TEST_BASE}/file.txt",
      "dest"                => dest,
      "checksum"            => "sha256:#{FILE_CHECKSUM}",
      "mode"                => "0600",
      "_ansible_check_mode" => "true",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("file already exists but file attributes changed")
    (File.info(dest).permissions.value & 0o777).must_equal(0o644)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "re-fetches an existing dest without force and without checksum, reporting changed when the URL content differs" do
    # Real bug found benchmarking buluma.fish (round952314): its "Add
    # fish repository key" task (get_url, no checksum:, no force:) hits
    # the live keyserver.ubuntu.com lookup, whose response can differ
    # between runs. ansible-core's get_url always performs the HTTP
    # request when dest exists (a conditional GET keyed on dest's mtime,
    # or a HEAD in check mode), then decides changed by comparing the
    # freshly fetched content's SHA1 against the existing dest file's
    # SHA1 - even with no checksum: param at all. krikri used to
    # short-circuit to ok purely on dest existence, never making a
    # request, so a warm rerun could never report changed: true where
    # Ansible sometimes did.
    dest = File.tempname("get-url-spec")
    File.write(dest, "pre-existing, untouched")

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "is idempotent on an existing dest without force and without checksum when the URL content already matches" do
    # Same root cause as the spec above, other half of the behavior:
    # the fetch must happen (Ansible always requests), but matching
    # content still converges to changed: false, not a forced rewrite.
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest})

    result["changed"].as_bool.must_equal(false)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "reports Ansible's OK (<n> bytes) / status_code: 200 success shape on a fresh download" do
    # Live-verified against ansible-core 2.19.11: the 200 exit is
    # module.exit_json(msg=info['msg'], status_code=info['status'], **result)
    # where urls.py built info['msg'] as "OK (%s bytes)" % the final
    # response's Content-Length. Previously krikri said plain "OK" with
    # no status_code at all.
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest})

    result["msg"].as_s.must_equal("OK (#{FILE_CONTENT.bytesize} bytes)")
    result["status_code"].as_i.must_equal(200)
    result["changed"].as_bool.must_equal(true)
    result["checksum_dest"].raw.must_equal(nil)
    result["checksum_src"].as_s.wont_be_empty
    result["src"].as_s.wont_be_empty
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "short-circuits with Ansible's 304 shape on a conditional GET answered not-modified" do
    # Real url_get's 304 branch: exit_json(url, dest, changed=False,
    # msg=info['msg'] ("HTTP Error 304: Not Modified"), status_code=304,
    # elapsed) - no checksum/md5/src keys, since no content came back.
    # Previously krikri had no conditional GET at all: an existing dest
    # without force: always re-downloaded in full.
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)
    File.touch(dest, COND_TIME)

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/conditional.txt", "dest" => dest})

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("HTTP Error 304: Not Modified")
    result["status_code"].as_i.must_equal(304)
    result["checksum_src"]?.must_be_nil
    result["checksum_dest"]?.must_be_nil
    result["md5sum"]?.must_be_nil
    result["src"]?.must_be_nil
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "treats a 304 carrying a non-zero Content-Length as not modified (issue #3277)" do
    # Real haproxy.org answers a conditional GET with 304 AND the
    # resource's Content-Length. Python's http.client ignores
    # Content-Length on a bodyless status; Crystal's parser used to build
    # a body for it and raise "Status 304 should not have a body".
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)
    File.touch(dest, COND_TIME)

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/conditional-length.txt", "dest" => dest})

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("HTTP Error 304: Not Modified")
    result["status_code"].as_i.must_equal(304)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "falls through to the full download and Ansible's OK shape when the conditional GET is answered 200" do
    # A server that ignores If-Modified-Since (or a dest whose mtime is
    # older than the remote's) answers 200: real re-downloads and decides
    # by SHA1 compare - changed: false, but with the same
    # "OK (<n> bytes)"/status_code: 200 exit and checksum_dest set.
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)
    File.touch(dest, COND_TIME)

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest})

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("OK (#{FILE_CONTENT.bytesize} bytes)")
    result["status_code"].as_i.must_equal(200)
    result["checksum_dest"].as_s.must_equal(result["checksum_src"].as_s)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "sends If-Modified-Since from dest's mtime without force, and cache-control: no-cache with force" do
    # Real fetch_url's cache-control branch: force carries
    # "cache-control: no-cache"; the unforced conditional GET carries
    # If-Modified-Since. A checksum MISMATCH must also take the forced
    # shape (real sets force=True for the re-download - last_mod_time may
    # be newer than the remote), which the third run below asserts.
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)
    File.touch(dest, COND_TIME)

    PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/echo-condition.txt", "dest" => dest})
    File.read(dest).must_equal("cc=none:ims=yes")

    File.touch(dest, COND_TIME)
    PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/echo-condition.txt", "dest" => dest, "force" => "yes"})
    File.read(dest).must_equal("cc=no-cache:ims=no")

    # Checksum mismatch -> forced re-download (cache-control, no
    # If-Modified-Since). The echo body is deterministic, so its own
    # sha256 completes the download successfully after the header is
    # observed.
    File.touch(dest, COND_TIME)
    digest = OpenSSL::Digest.new("SHA256")
    digest.update("cc=no-cache:ims=no")
    result = PluginSpecHelper.run("get_url", {
      "url"      => "#{GET_URL_TEST_BASE}/echo-condition.txt",
      "dest"     => dest,
      "checksum" => "sha256:#{digest.final.hexstring}",
    })
    File.read(dest).must_equal("cc=no-cache:ims=no")
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "reports the pre-move dest sha1 as checksum_dest when a 200 re-download changes the content" do
    # Real computes result['checksum_dest'] = sha1(dest) BEFORE the
    # compare-and-move, so a content-changing re-download reports the OLD
    # content's sha1 there (live-verified 2.19.11), not null - null only
    # when dest did not exist at all.
    dest = File.tempname("get-url-spec")
    File.write(dest, "stale-old-content")
    File.touch(dest, COND_TIME)
    digest = OpenSSL::Digest.new("SHA1")
    digest.update("stale-old-content")
    old_sha1 = digest.final.hexstring

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    result["checksum_dest"].as_s.must_equal(old_sha1)
    result["checksum_src"].as_s.wont_equal(old_sha1)
    result["msg"].as_s.must_equal("OK (#{FILE_CONTENT.bytesize} bytes)")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "reports status_code: null for a file:// source like Ansible's status-less local result" do
    # urllib's file handler sets no info['status'], so Ansible's final
    # info.get('status', '') serializes as null (live-verified 2.19.11),
    # while the msg still carries the local file's size as
    # "OK (<n> bytes)" from the handler's own Content-length.
    src = File.tempname("get-url-spec-src")
    File.write(src, FILE_CONTENT)
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {"url" => "file://#{src}", "dest" => dest})

    result["msg"].as_s.must_equal("OK (#{FILE_CONTENT.bytesize} bytes)")
    result["status_code"].raw.must_equal(nil)
    result["changed"].as_bool.must_equal(true)
  ensure
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "overwrites an existing dest when force is given" do
    dest = File.tempname("get-url-spec")
    File.write(dest, "stale content")

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "force" => "yes"})

    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "keeps an existing dest's own mode across the same-filesystem rename, and names the backup like backup_local" do
    # The kpg get_url fixture (issue #2254) stages under a `tmp_dest:` on
    # dest's own filesystem, so the final move is a plain rename of the
    # staging temp onto dest. Real's atomic_move carries an existing
    # dest's mode and owner onto that temp first (keep_dest_attrs,
    # get_url.py passes no override); without it the rename landed the
    # temp's own 0666 & ~umask and a 0640 dest came back 0664 where
    # ansible leaves it 0640.
    dest = File.tempname("get-url-spec")
    File.write(dest, "stale content")
    File.chmod(dest, 0o640)

    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "backup" => "yes",
      "force" => "yes", "tmp_dest" => File.dirname(dest),
    })

    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
    File.info(dest).permissions.value.must_equal(0o640)

    # backup_local's `<path>.<pid>.<YYYY-MM-DD@HH:MM:SS>~`: the pid is
    # the per-invocation serial standing in for the fresh module process.
    backups = Dir.glob("#{dest}.*~")
    backups.size.must_equal(1)
    backups.first.must_match(/\A#{Regex.escape(dest)}\.\d+\.\d{4}-\d\d-\d\d@\d\d:\d\d:\d\d~\z/)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
    Dir.glob("#{dest}.*~").each { |backup| File.delete(backup) } if dest
  end

  it "is idempotent when force is given but the existing content already matches (no checksum needed)" do
    # Real bug found benchmarking geerlingguy.jenkins: its own "Add
    # Jenkins apt repository key." task uses force: true (Ansible's own get_url semantics: force: true means "always
    # re-fetch, bypassing freshness checks" - NOT "always report
    # changed"; it still compares the freshly downloaded content
    # against dest: before deciding changed). Previously
    # unconditionally returned changed: true after every force:
    # download regardless of whether the content actually differed, so
    # this exact task reported changed forever on a real host, never
    # converging.
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "force" => "yes"})

    result["changed"].as_bool.must_equal(false)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "reports changed without writing dest under check_mode" do
    # Ansible still requests the URL under --check (a HEAD), then skips
    # the move - a missing dest is always would-change.
    dest = File.tempname("get-url-spec")

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    File.exists?(dest).must_equal(false)
  end

  it "settles to changed: false on a check_mode conditional GET answered 304 (issue #1032)" do
    # Issue #1032 (adriano-di-giovanni.node-js's "download setup script"
    # in a check phase): Ansible conditionally HEADs the URL under
    # --check and settles to ok when the server answers 304, while krikri
    # skipped the request entirely and always reported changed: true -
    # the recap then read changed=1 against Ansible's changed=0.
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)
    File.touch(dest, COND_TIME)

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/conditional.txt", "dest" => dest, "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("HTTP Error 304: Not Modified")
    result["status_code"].as_i.must_equal(304)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "compares dest against an EMPTY source on a check_mode 200, like Ansible's HEAD" do
    # get_url.py's check-mode exit compares the staged copy's sha1
    # against dest's - and the check-mode request is a HEAD, so that copy
    # is empty (Ansible's own documented detail: "the changed status will
    # reflect comparison to an empty source file", live-verified against
    # ansible-core 2.21.6). A dest holding the URL's exact content still
    # reports changed: true; only a 304 settles to changed: false. The
    # result carries no status_code/md5sum - this exit precedes both.
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    result["checksum_src"].as_s.must_equal(sha1_of(""))
    result["checksum_dest"].as_s.must_equal(sha1_of(FILE_CONTENT))
    result.as_h.keys.must_equal([
      "msg", "changed", "checksum_dest", "checksum_src", "dest",
      "elapsed", "url", "src", "uid", "gid", "owner", "group", "mode", "state", "size",
    ])
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "stages the FULL body for a redirected check_mode HEAD on a pre-3.13 Python" do
    # Issue #1101 (devsoul.codeception's "Install Codeception.":
    # http://codeception.com/codecept.phar 301 -> https, ubuntu 22.04 /
    # python 3.10). Real get_url's module runs under the target's own
    # Python, and only 3.13's urllib keeps a redirected HEAD a HEAD -
    # before that, HTTPRedirectHandler.redirect_request builds the
    # follow-up Request without a method, so it goes out as a GET and the
    # staged copy holds the WHOLE body. That makes the check-mode
    # checksum comparison against an already-converged dest report ok,
    # where krikri (keeping the HEAD, so staging nothing) called it
    # changed and diverged.
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/redirect.txt", "dest" => dest, "_ansible_check_mode" => "true"},
      {"ansible_python_interpreter" => fake_python_reporting_version(3, 10)})

    result["changed"].as_bool.must_equal(false)
    result["checksum_src"].as_s.must_equal(sha1_of(FILE_CONTENT))
    result["checksum_dest"].as_s.must_equal(sha1_of(FILE_CONTENT))
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "keeps the HEAD across a redirect on Python 3.13, so a converged dest still reports changed" do
    # The other side of issue #1101: 3.13's redirect_request passes the
    # original method on, so the redirected request is still a HEAD and
    # the staged copy stays empty - Ansible then reports changed for a
    # dest that already matches. Both halves must hold, or krikri would
    # trade the old divergence for its mirror image on 3.13 targets.
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/redirect.txt", "dest" => dest, "_ansible_check_mode" => "true"},
      {"ansible_python_interpreter" => fake_python_reporting_version(3, 13)})

    result["changed"].as_bool.must_equal(true)
    result["checksum_src"].as_s.must_equal(sha1_of(""))
    result["checksum_dest"].as_s.must_equal(sha1_of(FILE_CONTENT))
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "sends a real HEAD under check_mode, like Ansible's URL validation" do
    # The fixture answers 200 to HEAD but 405 to GET, so this only passes
    # with the verb Ansible itself uses for its check-mode validation.
    dest = File.tempname("get-url-spec")

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/head-only.txt", "dest" => dest, "_ansible_check_mode" => "true"})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["msg"].as_s.must_equal("OK (#{FILE_CONTENT.bytesize} bytes)")
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "compares real content for a file:// URL under check_mode (its handler ignores the method)" do
    # urllib's FileHandler returns the file's bytes whatever the request
    # method is, so the staged copy is the full content and check mode
    # converges like a real run (live-verified vs ansible-core 2.21.6).
    src = File.tempname("get-url-spec-src")
    dest = File.tempname("get-url-spec")
    File.write(src, FILE_CONTENT)
    File.write(dest, FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {"url" => "file://#{src}", "dest" => dest, "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(false)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  ensure
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "reports ok under check_mode when the conditional HEAD is answered 304" do
    # Issue #1039 (awasilyev.tomcat-container's "Install dumb init",
    # round 29903302): real get_url's --check run sends HEAD with
    # If-Modified-Since (method = 'HEAD' if module.check_mode else 'GET'),
    # and a converged dest short-circuits on the server's 304 to
    # changed: false ("ok"). krikri made no request at all in check mode
    # and unconditionally reported changed: true. The 304 exit is shared
    # with the non-check conditional GET - the same url_get branch in
    # get_url.py either way. Live-verified against ansible-core 2.19.11
    # on the round's own GitHub release URL.
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)
    File.touch(dest, COND_TIME)

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/conditional.txt", "dest" => dest, "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("HTTP Error 304: Not Modified")
    result["status_code"].as_i.must_equal(304)
    result["checksum_src"]?.must_be_nil
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "compares against an empty source under check_mode: a converged dest still reports changed" do
    # get_url.py's check-mode 200 exit compares sha1 of the staged HEAD
    # body (always EMPTY) against sha1(dest) - Ansible's documented
    # "the changed status will reflect comparison to an empty source
    # file" / "will report incorrect changed status" - so a dest that
    # already matches the URL's content reports changed: true with
    # checksum_src = sha1 of empty whenever the server answers 200 rather
    # than 304. That exit also carries no status_code/md5sum keys and
    # drops the staged file (get_url.py's os.remove(tmpsrc)). Live-
    # verified against ansible-core 2.19.11 (issue #1039, with the dest
    # aged past the server's Last-Modified so If-Modified-Since cannot
    # short-circuit).
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(true)
    result["checksum_src"].as_s.must_equal(sha1_of(""))
    result["checksum_dest"].as_s.must_equal(sha1_of(FILE_CONTENT))
    result["msg"].as_s.must_equal("OK (#{FILE_CONTENT.bytesize} bytes)")
    result["status_code"]?.must_be_nil
    result["md5sum"]?.must_be_nil
    File.read(dest).must_equal(FILE_CONTENT)
    File.exists?(result["src"].as_s).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "compares real content under check_mode for a file:// source, whose handler ignores the HEAD method" do
    # Live-verified against ansible-core 2.19.11: check mode does request
    # method HEAD, but urllib's FileHandler serves the whole file
    # regardless of method, so a file:// copy whose dest already matches
    # reports ok (changed: false, checksum_src == checksum_dest == the
    # real content's sha1) where an http(s) source compares against the
    # empty HEAD body instead.
    src = File.tempname("get-url-spec-src")
    File.write(src, FILE_CONTENT)
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {"url" => "file://#{src}", "dest" => dest, "_ansible_check_mode" => "true"})

    result["changed"].as_bool.must_equal(false)
    result["checksum_src"].as_s.must_equal(sha1_of(FILE_CONTENT))
    result["checksum_dest"].as_s.must_equal(sha1_of(FILE_CONTENT))
    result["msg"].as_s.must_equal("OK (#{FILE_CONTENT.bytesize} bytes)")
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "fails clearly on a 404" do
    dest = File.tempname("get-url-spec")

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/missing.txt", "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  # Every failure shape below is Ansible's own url_get branch
  # (get_url.py) driven by the status the Ansible module's fetch_url
  # folds its exceptions into - `info['status'] == -1` fails with
  # msg=info['msg'] and NO status_code, anything else that is not 200
  # fails with msg="Request failed", status_code=info['status'] and
  # response=info['msg']. krikri used to report every download failure as
  # "failed to download <url>: ..." plus a made-up `status_code: -1`.
  # Live-verified against ansible-core 2.19.11 (localhost playbooks,
  # connection: local, the failed result registered and dumped).
  describe "generic download-failure shapes" do
    it "reports a non-200 response as Ansible's 'Request failed' branch (msg, status_code, response)" do
      dest = File.tempname("get-url-spec")

      result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/missing.txt", "dest" => dest})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Request failed")
      result["status_code"].as_i.must_equal(404)
      # The HTTPError text, with the reason phrase that came off the
      # server's own status line.
      result["response"].as_s.must_match(/\AHTTP Error 404: \S+/)
      result["url"].as_s.must_equal("#{GET_URL_TEST_BASE}/missing.txt")
      result["dest"].as_s.must_equal(dest)
      assert_fast_elapsed(result)
      File.exists?(dest).must_equal(false)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "resolves a scheme-less proxy value as an authority, like urllib (issue #2666)" do
      # urllib's _parse_proxy reads "not-a-url" as a host:port authority
      # and resolves that host ([Errno -2]); an opaque-URI parse resolved
      # "" instead ([Errno -5]). The assertion is on the errno text only:
      # the resolver's latency (and with it elapsed) varies per run.
      dest = File.tempname("get-url-spec")
      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest,
        "_environment" => {"http_proxy" => "not-a-url-2666.invalid"}.to_json,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_include("[Errno -2] Name or service not known")
      File.exists?(dest).must_equal(false)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports a refused connect with fetch_url's URLError text and no status_code" do
      dest = File.tempname("get-url-spec")
      closed_server = TCPServer.new("127.0.0.1", 0)
      closed_port = closed_server.local_address.port
      closed_server.close

      result = PluginSpecHelper.run("get_url", {"url" => "http://127.0.0.1:#{closed_port}/x", "dest" => dest})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Request failed: <urlopen error [Errno 111] Connection refused>")
      result["url"].as_s.must_equal("http://127.0.0.1:#{closed_port}/x")
      result["dest"].as_s.must_equal(dest)
      assert_fast_elapsed(result)
      result["status_code"]?.must_be_nil
      result["response"]?.must_be_nil
      File.exists?(dest).must_equal(false)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports an unknown URL TYPE as fetch_url's URLError text, with dest and elapsed" do
      # A URL whose type urllib's opener has no handler for dies in
      # UnknownHandler (not in Request's constructor), so it comes back
      # as info['msg'] at status -1 - the same shape as a refused
      # connect, not the ValueError shape of a type-less URL below.
      dest = File.tempname("get-url-spec")

      result = PluginSpecHelper.run("get_url", {"url" => "gopher://127.0.0.1:1/x", "dest" => dest})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Request failed: <urlopen error unknown url type: gopher>")
      result["url"].as_s.must_equal("gopher://127.0.0.1:1/x")
      result["dest"].as_s.must_equal(dest)
      result["status_code"]?.must_be_nil
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "rejects a URL path with a space before sending a request" do
      dest = File.tempname("get-url-spec")

      result = PluginSpecHelper.run("get_url", {"url" => "http://127.0.0.1:1/a b.gpg", "dest" => dest})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("An unknown error occurred: URL can't contain control characters. '/a b.gpg' (found at least ' ')")
      result["status_code"]?.must_be_nil
      result["response"]?.must_be_nil
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "rejects a URL path with a newline before sending a request" do
      # Same failure class as the space above, seen in the wild as a
      # templating accident inside a version-pinned download URL - the
      # newline renders as Python repr's literal \n in the message.
      dest = File.tempname("get-url-spec")
      url = "https://dl.google.com/go/go1.27.3\ntime X\n.linux-amd64.tar.gz"

      result = PluginSpecHelper.run("get_url", {"url" => url, "dest" => dest})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("An unknown error occurred: URL can't contain control characters. '/go/go1.27.3\\ntime X\\n.linux-amd64.tar.gz' (found at least '\\n')")
      result["status_code"]?.must_be_nil
      result["response"]?.must_be_nil
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports Python's ascii-encode failure for a single non-ASCII byte in the request target" do
      # http.client encodes the request line as ASCII before any network
      # I/O, so a non-ASCII character (here a non-breaking space from a
      # copy-pasted URL) fails the task with UnicodeEncodeError's own text
      # and no dest/elapsed - the ValueError result shape, not a request
      # failure. Position counts from the "GET " prefix.
      dest = File.tempname("get-url-spec")

      result = PluginSpecHelper.run("get_url", {"url" => "http://127.0.0.1:1/a\u{a0}b.gpg", "dest" => dest})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("'ascii' codec can't encode character '\\xa0' in position 6: ordinal not in range(128)")
      result["url"].as_s.must_equal("http://127.0.0.1:1/a\u{a0}b.gpg")
      result["status"].as_i.must_equal(-1)
      result["dest"]?.must_be_nil
      result["elapsed"]?.must_be_nil
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "counts the check-mode HEAD request line in the ascii-encode failure position" do
      # get_url.py: `method = 'HEAD' if module.check_mode else 'GET'` - the
      # UnicodeEncodeError position counts the whole request line, so
      # --check's "HEAD <target> HTTP/1.1" reports positions one higher
      # than the GET request line for the same target. This is the exact
      # inofix.acme-tiny-sign URL from round29908300, where ansible-playbook
      # said "position 35" under --check while a GET-position-only
      # emulation said 34.
      dest = File.tempname("get-url-spec")

      result = PluginSpecHelper.run("get_url", {
        "url"                 => "https://raw.githubusercontent.com/diafygi/acme-tiny/master/acme\u{a0}tiny.py",
        "dest"                => dest,
        "_ansible_check_mode" => "true",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("'ascii' codec can't encode character '\\xa0' in position 35: ordinal not in range(128)")
      result["url"].as_s.must_equal("https://raw.githubusercontent.com/diafygi/acme-tiny/master/acme\u{a0}tiny.py")
      result["status"].as_i.must_equal(-1)
      result["dest"]?.must_be_nil
      result["elapsed"]?.must_be_nil
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports Python's ascii-encode failure for a run of non-ASCII characters in the request target" do
      dest = File.tempname("get-url-spec")

      result = PluginSpecHelper.run("get_url", {"url" => "https://127.0.0.1:1/\u{4e2d}\u{6587}", "dest" => dest})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("'ascii' codec can't encode characters in position 5-6: ordinal not in range(128)")
      result["status"].as_i.must_equal(-1)
      result["dest"]?.must_be_nil
      result["elapsed"]?.must_be_nil
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "shows a printable non-ASCII character literally in the ascii-encode failure" do
      dest = File.tempname("get-url-spec")

      result = PluginSpecHelper.run("get_url", {"url" => "https://127.0.0.1:1/\u{4e2d}", "dest" => dest})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("'ascii' codec can't encode character '\u{4e2d}' in position 5: ordinal not in range(128)")
      result["status"].as_i.must_equal(-1)
      result["dest"]?.must_be_nil
      result["elapsed"]?.must_be_nil
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "splits Python's URL typing the way urllib does (no RFC scheme required)" do
      # Python's own type split is `([^/:]+):` - everything up to the
      # first colon, so "127.0.0.1:80/x" types as "127.0.0.1" and gets
      # the UnknownHandler treatment, while a URL with no colon at all
      # raises the ValueError half (whose result carries url + status:
      # -1 and nothing else).
      dest = File.tempname("get-url-spec")

      typed = PluginSpecHelper.run("get_url", {"url" => "127.0.0.1:1/x", "dest" => dest})
      typed["msg"].as_s.must_equal("Request failed: <urlopen error unknown url type: 127.0.0.1>")
      typed["status_code"]?.must_be_nil

      typeless = PluginSpecHelper.run("get_url", {"url" => "wezwmn", "dest" => dest})
      typeless["msg"].as_s.must_equal("unknown url type: 'wezwmn'")
      typeless["url"].as_s.must_equal("wezwmn")
      typeless["status"].as_i.must_equal(-1)
      typeless["dest"]?.must_be_nil
      typeless["elapsed"]?.must_be_nil
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports a response-head timeout as fetch_url's OSError branch ('Connection failure: timed out')" do
      # A timeout while waiting for the response head is a bare
      # socket.timeout on urllib's side, i.e. the OSError handler's
      # "Connection failure: timed out" - not the URLError wording.
      hang_server = TCPServer.new("127.0.0.1", 0)
      hang_port = hang_server.local_address.port
      spawn do
        loop { hang_server.accept }
      rescue
        # the server was closed by the test
      end
      dest = File.tempname("get-url-spec")

      result = PluginSpecHelper.run("get_url", {
        "url" => "http://127.0.0.1:#{hang_port}/hang", "dest" => dest, "timeout" => "1",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Connection failure: timed out")
      result["url"].as_s.must_equal("http://127.0.0.1:#{hang_port}/hang")
      result["dest"].as_s.must_equal(dest)
      result["status_code"]?.must_be_nil
      File.exists?(dest).must_equal(false)
    ensure
      hang_server.try(&.close)
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports a body-read timeout from get_url's own copyfileobj handler (elapsed alone)" do
      # Once fetch_url has RETURNED, the staged write of the body is
      # get_url.py's own copyfileobj - whose failure carries elapsed only,
      # with no url and no dest.
      stall_server = TCPServer.new("127.0.0.1", 0)
      stall_port = stall_server.local_address.port
      spawn do
        loop do
          client = stall_server.accept
          # A Content-Length far past what is actually sent, then silence:
          # the response head arrives, the body never finishes.
          client.print("HTTP/1.1 200 OK\r\nContent-Length: 100\r\nContent-Type: text/plain\r\n\r\npartial")
          client.flush
        end
      rescue
        # the server was closed by the test
      end
      dest = File.tempname("get-url-spec")

      result = PluginSpecHelper.run("get_url", {
        "url" => "http://127.0.0.1:#{stall_port}/stall", "dest" => dest, "timeout" => "1",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("failed to create temporary content file: timed out")
      # elapsed is the real run time, so the 1s timeout shows up in it -
      # pinned as a lower bound only: scheduler delay under -p 8 can push
      # the whole-second read past 1.
      (result["elapsed"].as_i >= 1).must_equal(true)
      result["url"]?.must_be_nil
      result["dest"]?.must_be_nil
      result["status_code"]?.must_be_nil
      File.exists?(dest).must_equal(false)
    ensure
      stall_server.try(&.close)
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports an https response-head timeout with ssl's read-timeout text" do
      # Same wait, over TLS: live-verified against ansible-core 2.21, the
      # timeout lands inside ssl's read and its text is "The read
      # operation timed out", which fetch_url's OSError branch reports as
      # "Connection failure: The read operation timed out" (issue #984).
      # get_url must not flatten it to the plaintext socket wording.
      cert_path = PluginSpecHelper.tmp_path("hang.crt")
      key_path = PluginSpecHelper.tmp_path("hang.key")
      Process.run("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                              "-subj", "/CN=127.0.0.1", "-keyout", key_path, "-out", cert_path],
        output: Process::Redirect::Close, error: Process::Redirect::Close)
      tls = OpenSSL::SSL::Context::Server.new
      tls.certificate_chain = cert_path
      tls.private_key = key_path

      hang_server = TCPServer.new("127.0.0.1", 0)
      hang_port = hang_server.local_address.port
      spawn do
        loop do
          socket = hang_server.accept
          spawn do
            begin
              # The handshake completes, the request head is swallowed,
              # and no response head is ever written.
              conn = OpenSSL::SSL::Socket::Server.new(socket, context: tls, sync_close: true)
              while conn.gets
              end
            rescue
              # the client hung up, or the test closed the listener
            ensure
              socket.close rescue nil
            end
          end
        end
      rescue
        # the server was closed by the test
      end
      dest = File.tempname("get-url-spec")

      result = PluginSpecHelper.run("get_url", {
        "url" => "https://127.0.0.1:#{hang_port}/hang", "dest" => dest, "timeout" => "1",
        "validate_certs" => "no",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Connection failure: The read operation timed out")
      result["url"].as_s.must_equal("https://127.0.0.1:#{hang_port}/hang")
      result["status_code"]?.must_be_nil
      File.exists?(dest).must_equal(false)
    ensure
      hang_server.try(&.close)
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "words the body-read timeout reason by URL scheme" do
      # Live-verified against ansible-core: a TLS read timeout surfaces as
      # ssl.SSLError's "The read operation timed out", while a plaintext
      # socket read is socket.timeout's bare "timed out" - so the
      # copyfileobj reason text depends on the URL scheme
      # (see PluginHelpers::HTTPDownload.read_timeout_reason).
      Krikri::PluginHelpers::HTTPDownload.read_timeout_reason("https").must_equal("The read operation timed out")
      Krikri::PluginHelpers::HTTPDownload.read_timeout_reason("HTTPS").must_equal("The read operation timed out")
      Krikri::PluginHelpers::HTTPDownload.read_timeout_reason("http").must_equal("timed out")
    end

    it "words a failed OS write on the staged body as python's bare str(OSError)" do
      # Live-verified against ansible-core: a full staging filesystem fails
      # get_url's copyfileobj with "[Errno 28] No space left on device" -
      # errno and strerror only, with no path. The call that raises is the
      # file object's own write, so its OSError carries filename=None, while
      # Crystal's IO::Error text names the staging file ("write (<path>):
      # <strerror>"); ansible never prints that path.
      enospc = IO::Error.from_os_error("write", Errno::ENOSPC, target: "/tmp/tmp_ab12cd")
      Krikri::PluginHelpers::HTTPDownload.copy_failure_reason(enospc)
        .must_equal("[Errno 28] No space left on device")
      # Anything without an errno behind it keeps its own text, as
      # to_native() of a non-OSError exception does.
      Krikri::PluginHelpers::HTTPDownload.copy_failure_reason(Exception.new("boom"))
        .must_equal("boom")
    end

    it "reports a mid-body connection reset with python's str(OSError) text" do
      # Same handler, read side: ansible-core 2.21 answers a body reset mid
      # copy with "failed to create temporary content file: [Errno 104]
      # Connection reset by peer" (live-verified), so the reason must be the
      # OSError's errno + strerror and not Crystal's own socket wording.
      reset_server = TCPServer.new("127.0.0.1", 0)
      reset_port = reset_server.local_address.port
      spawn do
        loop do
          client = reset_server.accept
          # Drain the request head, then promise a body far longer than what
          # is sent and force a RST instead of a FIN (SO_LINGER 0).
          begin
            client.read_timeout = 1.second
            loop do
              line = client.gets("\r\n")
              break if line.nil? || line.strip.empty?
            end
          rescue
          end
          client.print("HTTP/1.1 200 OK\r\nContent-Length: 100000\r\nContent-Type: application/octet-stream\r\n\r\n")
          client.print("x" * 1000)
          client.flush
          client.linger = 0
          client.close
        end
      rescue
        # the server was closed by the test
      end
      dest = File.tempname("get-url-spec")

      result = PluginSpecHelper.run("get_url", {
        "url" => "http://127.0.0.1:#{reset_port}/reset", "dest" => dest, "timeout" => "10",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("failed to create temporary content file: [Errno 104] Connection reset by peer")
      result["url"]?.must_be_nil
      result["dest"]?.must_be_nil
      result["status_code"]?.must_be_nil
      File.exists?(dest).must_equal(false)
    ensure
      reset_server.try(&.close)
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports a peer that closes before any response as fetch_url's OSError branch" do
      # Issue #2319 (uspdev.vimspell's "Download languages"): the ftp.pl.vim.org
      # mirror hangs up mid-request, and ansible-core 2.21.6 reports
      # http.client's RemoteDisconnected text through fetch_url's OSError
      # branch (live-verified). krikri surfaced Crystal's own "Unexpected
      # end of http response" under "Request failed: <urlopen error ...>",
      # i.e. urllib's URLError branch, with no status_code either way.
      close_server = TCPServer.new("127.0.0.1", 0)
      close_port = close_server.local_address.port
      spawn do
        loop do
          client = close_server.accept
          begin
            client.read_timeout = 1.second
            loop do
              line = client.gets("\r\n")
              break if line.nil? || line.strip.empty?
            end
          rescue
          end
          # FIN, no response head at all.
          client.close
        end
      rescue
        # the server was closed by the test
      end
      dest = File.tempname("get-url-spec")

      result = PluginSpecHelper.run("get_url", {
        "url" => "http://127.0.0.1:#{close_port}/closed", "dest" => dest, "timeout" => "10",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Connection failure: Remote end closed connection without response")
      result["url"].as_s.must_equal("http://127.0.0.1:#{close_port}/closed")
      result["dest"].as_s.must_equal(dest)
      result["status_code"]?.must_be_nil
      File.exists?(dest).must_equal(false)
    ensure
      close_server.try(&.close)
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports a peer that resets before any response with python's str(OSError) text" do
      # Same branch, reset instead of a clean close: live-verified against
      # ansible-core 2.21.6, the msg is "[Errno 104] Connection reset by
      # peer". Crystal's own text here is "read (#<TCPSocket:0x...>):
      # Connection reset by peer", whose address and inspect no ansible
      # output ever contains.
      rst_server = TCPServer.new("127.0.0.1", 0)
      rst_port = rst_server.local_address.port
      spawn do
        loop do
          client = rst_server.accept
          begin
            client.read_timeout = 1.second
            loop do
              line = client.gets("\r\n")
              break if line.nil? || line.strip.empty?
            end
          rescue
          end
          client.linger = 0
          client.close
        end
      rescue
        # the server was closed by the test
      end
      dest = File.tempname("get-url-spec")

      result = PluginSpecHelper.run("get_url", {
        "url" => "http://127.0.0.1:#{rst_port}/reset-head", "dest" => dest, "timeout" => "10",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Connection failure: [Errno 104] Connection reset by peer")
      result["msg"].as_s.includes?("#<").must_equal(false)
      result["url"].as_s.must_equal("http://127.0.0.1:#{rst_port}/reset-head")
      result["dest"].as_s.must_equal(dest)
      result["status_code"]?.must_be_nil
      File.exists?(dest).must_equal(false)
    ensure
      rst_server.try(&.close)
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports a directory dest as the directory itself on a download failure" do
      # Real get_url only derives the filename from the final response,
      # which a failed request never produces - so a failed download into
      # a directory dest reports the DIRECTORY (with its stat metadata),
      # not a guessed <dir>/<name>.
      parent = PluginSpecHelper.tmp_path("geturl-dirdest-#{Random::Secure.hex(4)}")
      dest_dir = File.join(parent, "dl")
      Dir.mkdir_p(dest_dir)

      result = PluginSpecHelper.run("get_url", {"url" => "http://127.0.0.1:1/x", "dest" => dest_dir})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Request failed: <urlopen error [Errno 111] Connection refused>")
      result["dest"].as_s.must_equal(dest_dir)
      result["state"].as_s.must_equal("directory")
      result["status_code"]?.must_be_nil
    ensure
      FileUtils.rm_rf(parent) if parent
    end

    it "reports a checksum mismatch in Ansible's own wording and result shape" do
      # get_url.py verifies the checksum AFTER url_get and AFTER its
      # destination checks, so the failure carries the full module
      # result dict (checksum_src/checksum_dest/src/...) with
      # changed: false - nothing has been moved onto dest: yet.
      dest = File.tempname("get-url-spec")
      expected_wrong = "0" * 64

      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest,
        "checksum" => "sha256:#{expected_wrong}",
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      # the "it was" digest is the one of the REQUESTED algorithm, not
      # always sha1 (get_url.py: module.digest_from_file(tmpsrc, algorithm))
      result["msg"].as_s.must_match(/^The checksum for .+ did not match #{expected_wrong}; it was #{FILE_CHECKSUM}\.$/)
      result["checksum_src"].as_s.must_equal(sha1_of(FILE_CONTENT))
      result["checksum_dest"].raw.nil?.must_equal(true)
      result["dest"].as_s.must_equal(dest)
      result["url"].as_s.must_equal("#{GET_URL_TEST_BASE}/file.txt")
      result["src"].as_s.wont_be_empty
      File.exists?(dest).must_equal(false)
      # the staged copy is cleaned up, as Ansible's os.remove(tmpsrc) does
      File.exists?(result["src"].as_s).must_equal(false)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports a checksum mismatch over an existing dest with that dest's own SHA1 as checksum_dest" do
      dest = File.tempname("get-url-spec")
      existing = "what is already there\n"
      File.write(dest, existing)

      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest,
        "checksum" => "sha256:#{"0" * 64}",
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["checksum_dest"].as_s.must_equal(sha1_of(existing))
      File.read(dest).must_equal(existing)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports an unwritable destination directory after the download, not as a download failure" do
      # Root bypasses permission bits entirely: real get_url's own
      # writability check passes and the download lands, so there is no
      # denial to reproduce. The behavior is identical on any non-root
      # host.
      skip "permission-denial path: root bypasses the 0555 directory mode" if PluginSpecHelper.running_as_root?
      # Real get_url stages in its own remote tmp dir, so the download
      # itself succeeds and only get_url.py's own destination check
      # fails - with the full post-download result dict.
      root = PluginSpecHelper.tmp_path("geturl-ro-#{Random::Secure.hex(4)}")
      Dir.mkdir_p(root)
      File.chmod(root, 0o555)
      dest = File.join(root, "data.bin")

      result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest})

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("Destination #{root} is not writable")
      result["dest"].as_s.must_equal(dest)
      result["checksum_src"].as_s.must_equal(sha1_of(FILE_CONTENT))
      result["checksum_dest"].raw.nil?.must_equal(true)
      result["src"].as_s.wont_be_empty
      File.exists?(result["src"].as_s).must_equal(false)
      File.exists?(dest).must_equal(false)
    ensure
      File.chmod(root, 0o755) if root && Dir.exists?(root)
      FileUtils.rm_rf(root) if root
    end

    it "reports an unwritable existing dest, and an unreadable one, in Ansible's own wording" do
      # Same reason as the directory case above: 0444/0200 mean nothing
      # to uid 0.
      skip "permission-denial path: root bypasses the 0444/0200 file modes" if PluginSpecHelper.running_as_root?
      dest = File.tempname("get-url-spec")
      File.write(dest, "old content\n")
      File.chmod(dest, 0o444)

      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "force" => "true",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Destination #{dest} is not writable")
      result["checksum_dest"].raw.nil?.must_equal(true)
      File.read(dest).must_equal("old content\n")

      # writable but not readable is the second of Ansible's two checks
      File.chmod(dest, 0o200)
      unreadable = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "force" => "true",
      })

      unreadable["failed"].as_bool.must_equal(true)
      unreadable["msg"].as_s.must_equal("Destination #{dest} is not readable")
    ensure
      File.chmod(dest, 0o644) if dest && File.exists?(dest)
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "fails with 'Destination <dir> does not exist' instead of creating the parent directory" do
      # Real get_url never mkdir -p's a missing parent; it fails with
      # its own message, carrying the post-download result dict.
      root = PluginSpecHelper.tmp_path("geturl-missing-#{Random::Secure.hex(4)}")
      dest = File.join(root, "nodir", "data.bin")

      result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Destination #{File.dirname(dest)} does not exist")
      result["checksum_src"].as_s.must_equal(sha1_of(FILE_CONTENT))
      Dir.exists?(File.dirname(dest)).must_equal(false)
    ensure
      FileUtils.rm_rf(root) if root
    end

    it "fails a bare relative dest with Ansible's empty-dirname 'Destination  does not exist'" do
      # os.path.dirname("47") is "" (no separator at all), and "" is not a
      # directory - real get_url fails AFTER the download with "Destination
      #  does not exist" (empty interpolation, live-verified) instead of
      # treating the dest as relative to "." and succeeding (issue #1120).
      dir = PluginSpecHelper.tmp_path("geturl-reldst-#{Random::Secure.hex(4)}")
      Dir.mkdir_p(dir)

      result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => "47"}, chdir: dir)

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Destination  does not exist")
      result["dest"].as_s.must_equal("47")
      result["checksum_dest"].raw.nil?.must_equal(true)
      File.exists?(File.join(dir, "47")).must_equal(false)
    ensure
      FileUtils.rm_rf(dir) if dir
    end

    it "reports a failed CHECKSUM url fetch against the checksum url, like Ansible's own url_get call" do
      dest = File.tempname("get-url-spec")

      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest,
        "checksum" => "sha256:#{GET_URL_TEST_BASE}/no-such-sums.txt",
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Request failed")
      result["status_code"].as_i.must_equal(404)
      result["url"].as_s.must_equal("#{GET_URL_TEST_BASE}/no-such-sums.txt")
      result["dest"].as_s.must_equal(dest)
      File.exists?(dest).must_equal(false)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports a checksum file with no entry for the target in Ansible's wording, with no url/dest" do
      dest = File.tempname("get-url-spec")

      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest,
        "checksum" => "sha256:#{GET_URL_TEST_BASE}/sha256sums-no-match.txt",
      })

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal(
        "Unable to find a checksum for file 'file.txt' in '#{GET_URL_TEST_BASE}/sha256sums-no-match.txt'"
      )
      result["url"]?.must_be_nil
      result["dest"]?.must_be_nil
      File.exists?(dest).must_equal(false)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end
  end

  it "names a refused connect with urllib's own errno text" do
    # Live-verified against ansible-core 2.19.11: the msg for a refused
    # connect is urllib's URLError str(), "<urlopen error [Errno 111]
    # Connection refused>". krikri reported Crystal's connect wording
    # ("Error connecting to '127.0.0.1:<port>': Resource temporarily
    # unavailable") because Crystal 1.21.1's event loop raises the live
    # libc errno (EAGAIN) instead of the ECONNREFUSED the kernel recorded
    # (see PluginHelpers::SocketConnect).
    dest = File.tempname("get-url-spec")
    closed_server = TCPServer.new("127.0.0.1", 0)
    closed_port = closed_server.local_address.port
    closed_server.close

    result = PluginSpecHelper.run("get_url", {"url" => "http://127.0.0.1:#{closed_port}/x", "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("<urlopen error [Errno 111] Connection refused>")
    result["msg"].as_s.wont_include("Resource temporarily unavailable")
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "follows a redirect" do
    dest = File.tempname("get-url-spec")

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/redirect.txt", "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "sends a Set-Cookie response's cookie back on the next redirect hop" do
    # Ansible's fetch_url ALWAYS attaches a CookieJar + HTTPCookieProcessor
    # (urls.py), so each response's Set-Cookie feeds the jar and the next
    # request - every redirect hop included - carries the matching cookies
    # back. get_url used to send nothing, which made auth-flow redirect
    # chains diverge: xilonz.trellis_nixstats' agent download only
    # converges (to the login page ansible then happily saves) once the
    # flow's csrf/session cookies travel with the hops; a cookie-less
    # client is redirected forever and dies on the redirect budget with
    # "too many redirects" (issue #868).
    dest = File.tempname("get-url-spec")

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/cookie-set-echo.txt", "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal("nixflow=step1")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "converges a cookie-gated redirect chain instead of exhausting the redirect budget" do
    # The issue #868 shape itself: the gate keeps bouncing a cookie-less
    # client to itself (fresh URL each time, like the webpros login flow's
    # fresh flow ids) until "too many redirects"; with the cookie the
    # chain lands on a 200 and the download succeeds.
    dest = File.tempname("get-url-spec")

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/cookie-flow-start.txt", "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "keeps a host-only Set-Cookie scoped to the setting host across a cross-host redirect" do
    # A Set-Cookie without a Domain attribute is host-only (python's jar
    # stores it under the request host, ".local"-suffixed when dot-less),
    # so bouncing from 127.0.0.1 to localhost must NOT carry it - ansible
    # sends nothing where a whole-jar-everywhere implementation would leak
    # it to the redirect target.
    port = GET_URL_TEST_ADDRESS.port
    dest = File.tempname("get-url-spec")

    result = PluginSpecHelper.run("get_url", {"url" => "http://127.0.0.1:#{port}/cookie-host-hop.txt", "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal("none")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "fails on a 308 redirect on a pre-3.11 Python even when it carries a Location" do
    # get_url's fetch_url runs with follow_redirects='urllib2': redirects
    # follow urllib's own 301/302/303/307 set plus 308 only once Python
    # 3.11 registered http_error_308. On <=3.10 (the benchmark hosts of
    # issues #737 and #656) a 308 raises HTTPError instead: ansible reports
    # "Request failed", status_code 308, with the server's reason phrase as
    # the response (verified against ansible-core 2.19.11 + ansible's own
    # <=3.10 http_error_308 shim in urls.py).
    dest = File.tempname("get-url-spec")

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/redirect-308.txt", "dest" => dest},
      {"ansible_python_interpreter" => fake_python_reporting_version(3, 10)})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Request failed")
    result["status_code"].as_i.must_equal(308)
    result["response"].as_s.must_equal("HTTP Error 308: Permanent Redirect")
    result["url"].as_s.must_equal("#{GET_URL_TEST_BASE}/redirect-308.txt")
    result["dest"].as_s.must_equal(dest)
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "follows a 308 redirect on Python 3.11 and later" do
    # Issue #3104: viniciusfs.vagrant's get_url of
    # https://www.vagrantup.com/downloads.html answered 308 on a host whose
    # module Python is >=3.11, where urllib's HTTPRedirectHandler follows
    # it and ansible downloads the page. krikri hardcoded the <=3.10 set
    # and failed the task.
    dest = File.tempname("get-url-spec")

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/redirect-308.txt", "dest" => dest},
      {"ansible_python_interpreter" => fake_python_reporting_version(3, 11)})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "fails on a 308 redirect with no Location" do
    # Same failure shape as a Location-carrying 308 on a pre-3.11 Python:
    # the code is outside urllib's followed set, so the 308 itself is the
    # failure (issue #737).
    dest = File.tempname("get-url-spec")

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/redirect-308-noloc.txt", "dest" => dest},
      {"ansible_python_interpreter" => fake_python_reporting_version(3, 10)})

    result["failed"].as_bool.must_equal(true)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("Request failed")
    result["status_code"].as_i.must_equal(308)
    result["response"].as_s.must_equal("HTTP Error 308: Permanent Redirect")
    result["url"].as_s.must_equal("#{GET_URL_TEST_BASE}/redirect-308-noloc.txt")
    result["dest"].as_s.must_equal(dest)
    result["elapsed"].as_i.must_equal(0)
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "reports a redirect loop as HTTPError with status_code and response (issue #2666)" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/loop.txt", "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Request failed")
    result["status_code"].as_i.must_equal(302)
    result["response"].as_s.must_equal("HTTP Error 302: The HTTP server returned a redirect error that would lead to an infinite loop.\nThe last 30x error message was:\nFound")
    result["url"].as_s.must_equal("#{GET_URL_TEST_BASE}/loop.txt")
    result["dest"].as_s.must_equal(dest)
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "reports timeout: 0 as EINPROGRESS over http (issue #2666)" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "timeout" => "0"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Request failed: <urlopen error [Errno 115] Operation now in progress>")
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "names a directory-dest download after the redirect target, not the original URL path (Content-Disposition)" do
    # Real bug found benchmarking mrlesmithjr.guacamole (round 979121):
    # its download URL is apache.org/dyn/closer.cgi?action=download&...,
    # whose own path is just /dyn/closer.cgi. Real get_url derives a
    # directory-dest filename AFTER the request (final response's
    # Content-Disposition, else the FINAL post-redirect URL's basename);
    # krikri derived it up front from the original URL, landing the file
    # at <dir>/closer.cgi so the role's next unarchive task failed with
    # "Source ... failed to transfer" while Ansible had already put
    # the tarball where unarchive expected it.
    dest_dir = File.join(File.tempname("get-url-spec"), "dl")
    Dir.mkdir_p(dest_dir)

    result = PluginSpecHelper.run("get_url", {
      "url"  => "#{GET_URL_TEST_BASE}/dyn/closer.cgi?action=download&filename=guac/1.0/source/pkg-1.0.tar.gz",
      "dest" => dest_dir,
    })

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["dest"].as_s.must_equal(File.join(dest_dir, "pkg-1.0.tar.gz"))
    File.read(File.join(dest_dir, "pkg-1.0.tar.gz")).must_equal(FILE_CONTENT)
    File.exists?(File.join(dest_dir, "closer.cgi")).must_equal(false)
  ensure
    FileUtils.rm_rf(dest_dir) if dest_dir && Dir.exists?(dest_dir)
  end

  it "falls back to the final URL's basename for a directory dest when no Content-Disposition is sent" do
    dest_dir = File.join(File.tempname("get-url-spec"), "dl")
    Dir.mkdir_p(dest_dir)

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/bare-cgi", "dest" => dest_dir})

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["dest"].as_s.must_equal(File.join(dest_dir, "pkg-1.0.tar.gz"))
    File.read(File.join(dest_dir, "pkg-1.0.tar.gz")).must_equal(FILE_CONTENT)
  ensure
    FileUtils.rm_rf(dest_dir) if dest_dir && Dir.exists?(dest_dir)
  end

  it "names a directory-dest download index.html when the URL's path ends in a slash" do
    # Python's os.path.basename keeps the empty tail of a trailing-slash
    # path ("/ffmpeg/" -> ""), so Ansible saves such a download under its
    # index.html fallback; Crystal's File.basename strips the slash and
    # would write <dir>/ffmpeg. Found benchmarking ucsdlib.ffmpeg (issue
    # #231): its https://johnvansickle.com/ffmpeg/ fetch into a directory
    # dest then broke the role's next grep on index.html.
    parent = PluginSpecHelper.tmp_path("geturl-slash-#{Random::Secure.hex(4)}")
    dest_dir = File.join(parent, "dl")
    Dir.mkdir_p(dest_dir)

    result = PluginSpecHelper.run("get_url", {
      "url"  => "#{GET_URL_TEST_BASE}/ffmpeg/",
      "dest" => dest_dir,
    })

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["dest"].as_s.must_equal(File.join(dest_dir, "index.html"))
    File.read(File.join(dest_dir, "index.html")).must_equal(FILE_CONTENT)
  ensure
    FileUtils.rm_rf(parent) if parent
  end

  it "is idempotent on a directory-dest rerun (always re-requests, then content-compares the final dest)" do
    # Real get_url never short-circuits on a directory dest (its
    # dest-existence check is guarded by `not dest_is_dir` - the filename
    # isn't knowable before the request); idempotency comes from the
    # post-download SHA1 compare against the already-placed file.
    dest_dir = File.join(File.tempname("get-url-spec"), "dl")
    Dir.mkdir_p(dest_dir)
    File.write(File.join(dest_dir, "pkg-1.0.tar.gz"), FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/dyn/closer.cgi?filename=x", "dest" => dest_dir})

    result["changed"].as_bool.must_equal(false)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.exists?(File.join(dest_dir, "closer.cgi")).must_equal(false)
  ensure
    FileUtils.rm_rf(dest_dir) if dest_dir && Dir.exists?(dest_dir)
  end

  it "stages a directory-dest download in an ansible-tmp module dir like Ansible's src" do
    # Real get_url stages in module.tmpdir (the per-task ansible-tmp-
    # <epoch>-<pid>-<rand> dir under ~/.ansible/tmp) and reports THAT
    # staged path as the result's src, never dest-adjacent (issue #525:
    # krikri's src read /tmp/.get_url_* where ansible reported the
    # ansible-tmp path). The final move may then cross devices, covered
    # by move_into_place's EXDEV fallback (Ansible's own atomic_move
    # behavior). The staging dir is plugin-local, so it must also be
    # gone once the download landed.
    dest_dir = PluginSpecHelper.tmp_path("geturl-stage-#{Random::Secure.hex(4)}")
    Dir.mkdir_p(dest_dir)

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest_dir})

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    dest_file = File.join(dest_dir, "file.txt")
    result["dest"].as_s.must_equal(dest_file)
    File.read(dest_file).must_equal(FILE_CONTENT)
    src = result["src"].as_s
    File.dirname(src).must_match(%r{/\.ansible/tmp/ansible-tmp-[\d.\-]+\z})
    File.basename(src).must_match(/\Atmp[a-z0-9_]{8}\z/)
    File.exists?(src).must_equal(false)
    Dir.exists?(File.dirname(src)).must_equal(false)
  ensure
    FileUtils.rm_rf(dest_dir) if dest_dir && Dir.exists?(dest_dir)
  end

  it "stages a file-dest download in an ansible-tmp module dir and cleans it up (issue #525)" do
    # Same staging shape as the directory-dest case above, asserted on
    # the plain dest path the nginx role's "Decompress external modules"
    # task uses (dest: /tmp): the reported src is the staged tmp file in
    # an ansible-tmp module dir, and nothing is left behind.
    dest = File.join(PluginSpecHelper.tmp_path("geturl-stage2-#{Random::Secure.hex(4)}"), "file.txt")
    Dir.mkdir_p(File.dirname(dest))

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
    result["src"].as_s.must_match(%r{/\.ansible/tmp/ansible-tmp-[\d.\-]+/tmp[a-z0-9_]{8}\z})
    Dir.exists?(File.dirname(result["src"].as_s)).must_equal(false)
  ensure
    FileUtils.rm_rf(File.dirname(dest)) if dest && Dir.exists?(File.dirname(dest))
  end

  it "falls back to the system temp dir when remote_tmp cannot be created (issue #1353)" do
    # softasap.sa_loki_promtail downloads as `become_user: loki`, a
    # createhome: no user whose /home/loki does not exist. Real's
    # basic.py tmpdir then warns "Unable to use ... as temporary
    # directory, falling back to system default" and stages under
    # tempfile.gettempdir(); krikri used to crash on the mkdir and fail
    # the whole role run with "Plugin execution failed".
    skip "root bypasses the HOME permissions this fallback needs" if PluginSpecHelper.running_as_root?

    home = PluginSpecHelper.tmp_path("geturl-fallback-home-#{Random::Secure.hex(4)}")
    dest = File.join(PluginSpecHelper.tmp_path("geturl-fallback-dest-#{Random::Secure.hex(4)}"), "file.txt")
    FileUtils.mkdir_p(home)
    FileUtils.mkdir_p(File.dirname(dest))
    File.chmod(home, 0o555)
    begin
      result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest}, env: {"HOME" => home})

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read(dest).must_equal(FILE_CONTENT)
      basedir = File.join(home, ".ansible/tmp")
      cause = "[Errno 13] Permission denied: '#{File.join(home, ".ansible")}'"
      msg = "Unable to use '#{basedir}' as temporary directory, falling back to system default"
      result["warnings"]?.try(&.as_a?).try(&.map(&.as_s)).must_equal([
        "#{msg}: #{cause}\n\n#{msg}.\n\n<<< caused by >>>\n\n#{cause}",
      ])
      result["src"].as_s.must_match(%r{\A#{Regex.escape(Dir.tempdir)}/ansible-moduletmp-[\d.]+-[a-z0-9_]{8}/tmp[a-z0-9_]{8}\z})
      Dir.exists?(File.dirname(result["src"].as_s)).must_equal(false)
    ensure
      File.chmod(home, 0o755)
      FileUtils.rm_rf(home)
      FileUtils.rm_rf(File.dirname(dest))
    end
  end

  it "resolves a checksum URL by parsing the per-file hash from a sha256sums file" do
    # Real bug found benchmarking andrewrothstein.terraform (round 154 v3):
    # Ansible's get_url documents checksum: as accepting a URL
    # pointing at a sha256sums-format file, not just a literal hash -
    # parse_checksum stored the URL string itself as the "expected" hash,
    # which could never match a real download.
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "checksum" => "sha256:#{GET_URL_TEST_BASE}/sha256sums.txt",
    })

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "resolves a checksum URL that holds only a bare hash, no filename at all" do
    # Real bug found benchmarking githubixx.kubectl's own "Download
    # kubectl binary" task: dl.k8s.io publishes one "<binary>.sha512"
    # file per binary containing NOTHING but the hex hash (no filename,
    # unlike the multi-file sha256sums format above) - Ansible's
    # get_url accepts this shape directly. The sha*sums-style "<hash>
    # <filename>" parsing only ever matched a line with a filename
    # token to compare against, so a single bare-hash line never
    # matched anything and always raised "no checksum entry found",
    # even though the hash itself was right there on its own.
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "checksum" => "sha256:#{GET_URL_TEST_BASE}/file.txt.sha256-bare",
    })

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "fails when the checksum URL points to a sha256sums file with no matching entry" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "checksum" => "sha256:#{GET_URL_TEST_BASE}/sha256sums-no-match.txt",
    })

    result["failed"].as_bool.must_equal(true)
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "requires url and dest" do
    result = PluginSpecHelper.run("get_url", {"dest" => "/tmp/whatever"})
    result["failed"].as_bool.must_equal(true)

    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/file.txt"})
    result["failed"].as_bool.must_equal(true)
  end

  it "retries basic auth on a 401 challenge when force_basic_auth is unset (the default)" do
    # Real get_url's force_basic_auth default is false: the first request
    # goes out WITHOUT Authorization and one retry is made WITH it on a
    # 401 challenge (urllib's HTTPBasicAuthHandler) - previously this
    # plugin always sent the header up front instead (mirroring the
    # force_basic_auth: true flow).
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/auth.txt", "dest" => dest,
      "url_username" => "u1", "url_password" => "p1",
    })

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal("secret-authed")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "sends Basic auth on the first request when force_basic_auth is true" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/echo-auth.txt", "dest" => dest,
      "url_username" => "u1", "url_password" => "p1", "force_basic_auth" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal("Basic " + Base64.strict_encode("u1:p1"))
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "fails with a 401 when the credentials are wrong" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/auth.txt", "dest" => dest,
      "url_username" => "u1", "url_password" => "WRONG",
    })

    result["failed"].as_bool.must_equal(true)
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "authenticates with the username/password argument-spec aliases" do
    # `username:`/`password:` are url_argument_spec()'s aliases of
    # url_username/url_password. AnsibleModule resolves an alias into the
    # canonical key; krikri's validator resolves it for its own checks but the
    # plugin still receives the caller's own spelling, so reading only the
    # canonical key sent no credentials at all and died on the 401 (issue
    # #2625). copy/file read both spellings for attr/attributes the same way.
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/auth.txt", "dest" => dest,
      "username" => "u1", "password" => "p1",
    })

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal("secret-authed")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "authenticates with the credentials embedded in the URL" do
    # urllib hands a URL's own userinfo (`http://user:pass@host/path`, the form
    # get_url's documentation advertises) to its auth handler, so real
    # authenticates such a URL; krikri parsed userinfo only to mask it in the
    # reported `url:` and requested the file anonymously (issue #2625).
    dest = File.tempname("get-url-spec")
    host, port = GET_URL_TEST_ADDRESS.address, GET_URL_TEST_ADDRESS.port
    result = PluginSpecHelper.run("get_url", {
      "url" => "http://u1:p1@#{host}:#{port}/auth.txt", "dest" => dest,
    })

    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal("secret-authed")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "reports backup_file when backup: true took a backup" do
    # get_url.py: `if backup: if os.path.exists(dest): backup_file =
    # module.backup_local(dest)` ... `if backup_file: result['backup_file'] =
    # backup_file`. The key's position is fixed by the module's own dict order
    # too (it follows md5sum), which is why the result's key_order carries it
    # (issue #2625).
    dest = File.tempname("get-url-spec")
    File.write(dest, "stale dest content\n")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest,
      "force" => "true", "backup" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    backup_file = result["backup_file"].as_s
    backup_file.starts_with?(dest).must_equal(true)
    backup_file.ends_with?("~").must_equal(true)
    File.read(backup_file).must_equal("stale dest content\n")
    File.read(dest).must_equal(FILE_CONTENT)
    keys = result.as_h.keys
    keys.index!("backup_file").must_equal(keys.index!("md5sum") + 1)
  ensure
    if dest
      File.delete(dest) if File.exists?(dest)
      Dir.glob("#{dest}.*~").each { |leftover| File.delete(leftover) }
    end
  end

  it "reports no backup_file when no backup was taken" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "force" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    result["backup_file"]?.must_be_nil
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "requests identity encoding whether or not decompress is set" do
    # urllib's http.client puts `Accept-Encoding: identity` on every
    # request (putrequest) - decompress: only gates urls.py's own
    # GzipDecodedReader, never the request - so a compressing server
    # answers with the identity bytes real sees. Asking for identity is
    # also what keeps Crystal's HTTP::Client from judging the response's
    # Content-Encoding at all (see the "None" spec below).
    {"decompress false" => "false", "decompress unset" => nil}.each do |label, decompress|
      dest = File.tempname("get-url-spec")
      params = {"url" => "#{GET_URL_TEST_BASE}/echo-accept-encoding.txt", "dest" => dest}
      params["decompress"] = decompress if decompress
      result = PluginSpecHelper.run("get_url", params)

      result["changed"].as_bool.must_equal(true, label)
      File.read(dest).must_equal("identity", label)
      File.delete(dest) if File.exists?(dest)
    end
  end

  it "downloads a body whose Content-Encoding is not gzip (GCS's literal None)" do
    # Issue #2151: Google Cloud Storage answers arknoll.selenium's
    # selenium-server-standalone jar URL with `Content-Encoding: None` -
    # the stored content-encoding, and with nothing stored that value is
    # the string "None". Real ansible's urllib ignores an encoding it does
    # not know and stores the bytes; krikri let Crystal's HTTP::Client
    # validate the header, which abandons such a response and surfaces as
    # "Request failed: <urlopen error Unexpected end of http response>".
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/content-encoding-none.txt", "dest" => dest,
    })

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("OK (#{FILE_CONTENT.bytesize} bytes)")
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "transparently decompresses a gzip response by default (decompress unset)" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {"url" => "#{GET_URL_TEST_BASE}/gz-always.txt", "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal("gzip-body-here")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "stores a gzipped body verbatim when decompress is false" do
    # decompress: false is urls.py's "do not install GzipDecodedReader",
    # not "do not ask for gzip" - a server that gzips anyway (identity
    # request or not) leaves the file compressed on the wire, exactly as
    # real stores it.
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/gz-always.txt", "dest" => dest, "decompress" => "false",
    })

    result["changed"].as_bool.must_equal(true)
    # Re-gzipping here to build an expected byte string is only stable
    # within one second: Crystal's Gzip writer stamps the CURRENT unix
    # time into the header's MTIME field, and the server gzipped its own
    # copy when it answered, so a second boundary between the download
    # and this assert shifts the bytes by one (a run that straddled one
    # failed here on an otherwise identical payload). Compare what the
    # stored bytes mean instead - still verbatim on the wire (the gzip
    # magic survived, nothing inflated it) and the same body once
    # decompressed.
    stored = File.read(dest)
    stored.to_slice[0, 2].hexstring.must_equal("1f8b")
    Compress::Gzip::Reader.open(IO::Memory.new(stored), &.gets_to_end).must_equal("gzip-body-here")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "drops unredirected_headers after a redirect hop" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/redirect-auth.txt", "dest" => dest,
      "headers" => %({"Authorization": "Bearer token"}),
      "unredirected_headers" => %(["Authorization"]),
    })

    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal("no-auth-header")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "carries ordinary headers across a redirect hop by default" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/redirect-auth.txt", "dest" => dest,
      "headers" => %({"Authorization": "Bearer token"}),
    })

    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal("Bearer token")
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  describe "tmp_dest:" do
    it "stages the download in the given directory" do
      staging = File.join(Dir.tempdir, "get-url-spec-staging-#{Random.rand(1_000_000)}")
      Dir.mkdir(staging)
      dest = File.tempname("get-url-spec")
      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "tmp_dest" => staging,
      })

      result["changed"].as_bool.must_equal(true)
      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      File.read(dest).must_equal(FILE_CONTENT)
      Dir.children(staging).must_be_empty
    ensure
      FileUtils.rm_rf(staging) if staging
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "fails with Ansible's message when tmp_dest is a file" do
      tmp_file = File.tempname("get-url-spec-tmpdest")
      File.write(tmp_file, "x")
      dest = File.tempname("get-url-spec")
      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "tmp_dest" => tmp_file,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("#{tmp_file} is a file but should be a directory.")
      File.exists?(dest).must_equal(false)
    ensure
      File.delete(tmp_file) if tmp_file && File.exists?(tmp_file)
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "fails with Ansible's message when tmp_dest does not exist" do
      missing = File.join(Dir.tempdir, "get-url-spec-missing-#{Random.rand(1_000_000)}")
      dest = File.tempname("get-url-spec")
      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "tmp_dest" => missing,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("#{missing} directory does not exist.")
      File.exists?(dest).must_equal(false)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end
  end

  it "writes normally when unsafe_writes is given but the atomic move succeeds (param has no effect on a normal filesystem)" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "unsafe_writes" => "true",
    })

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "reconciles stale mode on the skip path and reports changed like Ansible" do
    # Real get_url runs set_fs_attributes_if_different even when the
    # download is skipped (no force, checksum matches), and a stale
    # file-common attribute flips the result to changed: true with msg
    # "file already exists but file attributes changed" - previously the
    # skip path applied mode/owner/group silently and always reported
    # changed: false, and owner: was its only reconciliation (no chattr
    # flags, no SELinux context).
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)
    File.chmod(dest, 0o644)

    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest,
      "checksum" => "sha256:#{FILE_CHECKSUM}", "mode" => "0600",
    })

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("file already exists but file attributes changed")
    (File.info(dest).permissions.value & 0o777).must_equal(0o600)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "reports changed: false on the skip path when the file-common attributes are already correct" do
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)
    File.chmod(dest, 0o600)

    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest,
      "checksum" => "sha256:#{FILE_CHECKSUM}", "mode" => "0600",
    })

    result["changed"].as_bool.must_equal(false)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "accepts '-'-prefixed attributes: (chattr flags) and reports changed like Ansible's set_attributes_if_different" do
    # Mirrors lineinfile_spec.cr's own attributes: spec (Ansible
    # reports changed unconditionally for '-'-prefixed requests,
    # ansible/ansible#33745). The dest lands on the default tempdir,
    # which rootless fuse-overlayfs containers back with a filesystem
    # that rejects every chattr flag op (Ansible fails the task
    # there identically) - skip the success-path pin on such a fs.
    skip "filesystem rejects chattr flag operations" unless PluginSpecHelper.chattr_clear_supported?
    dest = File.tempname("get-url-spec")
    File.write(dest, FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "attributes" => "-i",
    })

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)

    warm = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "attributes" => "-i",
    })
    falsey?(warm["failed"]?.try(&.as_bool)).must_equal(true)
    warm["changed"].as_bool.must_equal(true)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "accepts the SELinux context params as a no-op on a non-SELinux host (Ansible skips chcon entirely there)" do
    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {
      "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest,
      "seuser" => "system_u", "serole" => "object_r", "setype" => "etc_t", "selevel" => "s0",
    })

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "copies a file:// URL like Ansible's local-file handler, with full result metadata" do
    # Found via an ad-hoc CLI comparison sweep against Ansible
    # (2026-09-13): `ansible -m get_url -a "url=file:///etc/hostname
    # dest=/tmp/x"` succeeds and returns full stat metadata, while
    # krikri previously failed with "Unsupported scheme: file".
    src = File.tempname("get-url-spec-src")
    dest = File.tempname("get-url-spec")
    File.write(src, FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {"url" => "file://#{src}", "dest" => dest})

    result["changed"].as_bool.must_equal(true)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
    %w(checksum_src dest gid group md5sum mode owner size state uid url).each do |key|
      result[key]?.wont_be_nil("expected #{key} in result (Ansible's file:// get_url returns full stat metadata)")
    end
    result["size"].as_i.must_equal(FILE_CONTENT.size)
    result["state"].as_s.must_equal("file")
  ensure
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "serializes the success result in real get_url's key order (changed: true)" do
    # ansible-core 2.19.11's registered get_url result runs
    # msg, status_code, changed, checksum_dest, checksum_src, dest,
    # elapsed, url, src, md5sum, then add_path_info's stat block -
    # verified live via `{{ g | to_json }}` on a registered get_url
    # task (the -v dump sorts alphabetically, so the order is only
    # observable programmatically). krikri's wire result previously
    # led with its fixed `changed` header instead.
    src = File.tempname("get-url-spec-src")
    dest = File.tempname("get-url-spec")
    File.write(src, FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {"url" => "file://#{src}", "dest" => dest})

    result.as_h.keys.must_equal([
      "msg", "status_code", "changed", "checksum_dest", "checksum_src", "dest",
      "elapsed", "url", "src", "md5sum", "uid", "gid", "owner", "group", "mode", "state", "size",
    ])
  ensure
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "serializes the unchanged (content-matches) result in real get_url's key order" do
    src = File.tempname("get-url-spec-src")
    dest = File.tempname("get-url-spec")
    File.write(src, FILE_CONTENT)
    File.write(dest, FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {"url" => "file://#{src}", "dest" => dest})

    result["changed"].as_bool.must_equal(false)
    result.as_h.keys.must_equal([
      "msg", "status_code", "changed", "checksum_dest", "checksum_src", "dest",
      "elapsed", "url", "src", "md5sum", "uid", "gid", "owner", "group", "mode", "state", "size",
    ])
  ensure
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "is idempotent on a second file:// run (changed: false without force)" do
    src = File.tempname("get-url-spec-src")
    dest = File.tempname("get-url-spec")
    File.write(src, FILE_CONTENT)
    File.write(dest, FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {"url" => "file://#{src}", "dest" => dest})

    result["changed"].as_bool.must_equal(false)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  ensure
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "is idempotent on a second file:// run with force: true (content-compare, like the HTTP path)" do
    src = File.tempname("get-url-spec-src")
    dest = File.tempname("get-url-spec")
    File.write(src, FILE_CONTENT)
    File.write(dest, FILE_CONTENT)

    result = PluginSpecHelper.run("get_url", {"url" => "file://#{src}", "dest" => dest, "force" => "true"})

    result["changed"].as_bool.must_equal(false)
    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
  ensure
    File.delete(src) if src && File.exists?(src)
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "fails a file:// URL whose local source does not exist" do
    # Real urllib's FileHandler os.stat()s the local file and wraps the
    # OSError in a URLError, which fetch_url reports as
    # info['msg'] = "Request failed: <urlopen error ...>" with status
    # -1 - so get_url's url_get fails with msg=info['msg'] and NO
    # status_code (that key belongs to its non-200 branch).
    src = "#{File.tempname("get-url-spec-missing")}.never-created"
    dest = File.tempname("get-url-spec")

    result = PluginSpecHelper.run("get_url", {"url" => "file://#{src}", "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Request failed: <urlopen error [Errno 2] No such file or directory: '#{src}'>")
    result["url"].as_s.must_equal("file://#{src}")
    result["dest"].as_s.must_equal(dest)
    assert_fast_elapsed(result)
    result["status_code"]?.must_be_nil
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  # Ansible builds the request's SSL context BEFORE urllib parses the
  # URL (the Ansible module's Request.open: _configure_auth ->
  # make_context -> urllib.request.Request), so these failures happen with
  # no request at all - over a plain http:// URL, not only a broken one.
  # Every expectation here live-verified against ansible-core 2.19.11.
  describe "pre-request failures (real fetch_url's own handlers)" do
    it "fails a ciphers list that selects nothing, before any request" do
      dest = File.tempname("get-url-spec")
      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest,
        "ciphers" => %(["fdpfji", "ahatju"]),
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Connection failure: ('No cipher can be selected.',)")
      result["url"].as_s.must_equal("#{GET_URL_TEST_BASE}/file.txt")
      result["dest"].as_s.must_equal(dest)
      assert_fast_elapsed(result)
      # status_code belongs to the OTHER get_url failure (its non-200
      # "Request failed" branch), not to this one.
      result["status_code"]?.must_be_nil
      File.exists?(dest).must_equal(false)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports a directory dest as the directory itself, before any filename derivation" do
      # Real's pre-request failures fail_json with the module's own dest
      # param - the directory-dest filename is only derived after a
      # request completes - so a directory dest is named as the DIRECTORY.
      # Live-verified against ansible-core 2.19.11 (a garbage ciphers
      # list over a directory dest reports "dest": "<dir>", state:
      # directory). krikri used to name an up-front filename guess
      # (<dir>/<url basename>) here - the same wrong shape the
      # download-failure spec pins the other way for the request path.
      parent = PluginSpecHelper.tmp_path("geturl-dirdest-#{Random::Secure.hex(4)}")
      dest_dir = File.join(parent, "dl")
      Dir.mkdir_p(dest_dir)

      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest_dir,
        "ciphers" => %(["fdpfji", "ahatju"]),
      })

      result["failed"].as_bool.must_equal(true)
      result["dest"].as_s.must_equal(dest_dir)
      result["state"].as_s.must_equal("directory")
    ensure
      FileUtils.rm_rf(parent) if parent
    end

    it "accepts a ciphers list that selects something" do
      dest = File.tempname("get-url-spec")
      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest,
        "ciphers" => %(["ECDHE-RSA-AES256-GCM-SHA384"]),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["dest"].as_s.must_equal(dest)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "fails an unreadable client_cert with Ansible's OSError wording" do
      dest = File.tempname("get-url-spec")
      missing = PluginSpecHelper.tmp_path("no-such-client-cert-#{Random::Secure.hex(4)}.pem")
      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "client_cert" => missing,
      })

      result["msg"].as_s.must_equal("Connection failure: [Errno 2] No such file or directory")
      result["dest"].as_s.must_equal(dest)
      File.exists?(dest).must_equal(false)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "fails a client_cert that is a directory the way Ansible's open() does" do
      dest = File.tempname("get-url-spec")
      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "client_cert" => PluginSpecHelper.tmp_path("."),
      })

      result["msg"].as_s.must_equal("Connection failure: [Errno 21] Is a directory")
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "fails a junk client_cert over plain http before the request (issue #2666)" do
      # make_context loads the chain on every request, http included, so
      # a non-PEM cert file fails with CPython's PEM lib text even though
      # no TLS handshake would ever use it.
      dest = File.tempname("get-url-spec")
      junk = PluginSpecHelper.tmp_path("junk-client-cert-#{Random::Secure.hex(4)}.pem")
      File.write(junk, "not a pem\n")
      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "client_cert" => junk,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.starts_with?("Connection failure: [SSL] PEM lib (_ssl.c:").must_equal(true)
      result["dest"].as_s.must_equal(dest)
      File.exists?(dest).must_equal(false)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
      File.delete(junk) if junk && File.exists?(junk)
    end

    it "ignores a client_key that has no client_cert (Ansible never opens it)" do
      # make_context only calls load_cert_chain - the one call that reads
      # the keyfile - when client_cert is set.
      dest = File.tempname("get-url-spec")
      missing = PluginSpecHelper.tmp_path("no-such-client-key-#{Random::Secure.hex(4)}.pem")
      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest, "client_key" => missing,
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["dest"].as_s.must_equal(dest)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports the cipher failure ahead of a scheme-less URL's own error" do
      dest = File.tempname("get-url-spec")
      result = PluginSpecHelper.run("get_url", {
        "url" => "wezwmn", "dest" => dest, "ciphers" => %(["fdpfji"]),
      })

      result["msg"].as_s.must_equal("Connection failure: ('No cipher can be selected.',)")
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "reports the cipher failure ahead of a missing client_cert" do
      # make_context applies ciphers: (set_ciphers) BEFORE it loads the
      # client certificate chain, so a task carrying both a garbage cipher
      # list and a client_cert: file that does not exist fails with the
      # cipher error - live-verified against ansible-core 2.19.11 (get_url
      # with ciphers: [yrsmlh, uajhkq, dygslx] and a missing
      # client_cert: reports "Connection failure: ('No cipher can be
      # selected.',)"; the same missing client_cert with a real cipher
      # name reports the Errno 2 instead).
      dest = File.tempname("get-url-spec")
      missing = PluginSpecHelper.tmp_path("no-such-client-cert-#{Random::Secure.hex(4)}.pem")
      result = PluginSpecHelper.run("get_url", {
        "url" => "#{GET_URL_TEST_BASE}/file.txt", "dest" => dest,
        "ciphers" => %(["yrsmlh", "uajhkq", "dygslx"]),
        "client_cert" => missing, "client_key" => missing,
      })

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Connection failure: ('No cipher can be selected.',)")
      result["url"].as_s.must_equal("#{GET_URL_TEST_BASE}/file.txt")
      result["dest"].as_s.must_equal(dest)
      assert_fast_elapsed(result)
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "skips the request - and the preflight - for a dest that matches its checksum" do
      # get_url.py only short-circuits on an existing dest when a checksum
      # was given and matches, and that happens before url_get/fetch_url:
      # live-verified that this task is ok even with a ciphers list that
      # could not possibly have connected.
      dest = PluginSpecHelper.tmp_path("checksum-skip-#{Random::Secure.hex(4)}.txt")
      File.write(dest, FILE_CONTENT)
      digest = OpenSSL::Digest.new("SHA256")
      digest.update(FILE_CONTENT)

      result = PluginSpecHelper.run("get_url", {
        "url" => "wezwmn", "dest" => dest, "checksum" => "sha256:#{digest.final.hexstring}",
        "ciphers" => %(["fdpfji"]),
      })

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["msg"].as_s.must_equal("file already exists")
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end

    it "carries elapsed and url on the checksum-skip result" do
      # get_url.py's two "file already exists" exit_json calls spread its
      # module-level result dict (**result), so the skip result also
      # carries elapsed: 0 (the initial value; no download ran) and the
      # url it was given. Visible whenever another key is read off the
      # register:ed result, as marverix.chromium's
      # changed_when: "response.status_code != 200" is on a warm rerun -
      # ansible printed "elapsed": 0, "url": ... where krikri's dict
      # stopped after the stat block (issue #2440).
      dest = PluginSpecHelper.tmp_path("checksum-skip-shape-#{Random::Secure.hex(4)}.txt")
      File.write(dest, FILE_CONTENT)
      digest = OpenSSL::Digest.new("SHA256")
      digest.update(FILE_CONTENT)

      result = PluginSpecHelper.run("get_url", {
        "url" => "https://example.invalid/chromium.tar.xz", "dest" => dest,
        "checksum" => "sha256:#{digest.final.hexstring}",
      })

      result["msg"].as_s.must_equal("file already exists")
      result["elapsed"].as_i.must_equal(0)
      result["url"].as_s.must_equal("https://example.invalid/chromium.tar.xz")
    ensure
      File.delete(dest) if dest && File.exists?(dest)
    end
  end
end

# Issue 733 (webofmars.ovh-kernel): the role's get_url task points at
# ftp://ftp.ovh.net/..., which krikri used to reject with "Unsupported
# scheme: ftp" where urllib's FTPHandler performs a genuine FTP transfer -
# and, when the server hangs, fails with "<urlopen error timed out>".
describe "get_url plugin ftp://" do
  it "downloads over ftp:// through a passive-mode transfer" do
    port = start_ftp_server
    dest = File.tempname("get-url-spec")

    result = PluginSpecHelper.run("get_url", {"url" => "ftp://127.0.0.1:#{port}/file.txt", "dest" => dest})

    falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
    result["changed"].as_bool.must_equal(true)
    File.read(dest).must_equal(FILE_CONTENT)
    assert_fast_elapsed(result)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "reports a refused control connect as urllib's URLError(str(OSError)) text" do
    closed_server = TCPServer.new("127.0.0.1", 0)
    closed_port = closed_server.local_address.port
    closed_server.close

    dest = File.tempname("get-url-spec")
    result = PluginSpecHelper.run("get_url", {"url" => "ftp://127.0.0.1:#{closed_port}/file.txt", "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Request failed: <urlopen error [Errno 111] Connection refused>")
    result["url"].as_s.must_equal("ftp://127.0.0.1:#{closed_port}/file.txt")
    result["dest"].as_s.must_equal(dest)
    assert_fast_elapsed(result)
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "reports a 530 login failure as the bare reply line" do
    port = start_ftp_server(login_ok: false)
    dest = File.tempname("get-url-spec")

    result = PluginSpecHelper.run("get_url", {"url" => "ftp://127.0.0.1:#{port}/file.txt", "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Request failed: <urlopen error 530 Login incorrect>")
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "reports a 550 missing-file failure as the bare reply line" do
    port = start_ftp_server(serve_path: "/elsewhere.txt")
    dest = File.tempname("get-url-spec")

    result = PluginSpecHelper.run("get_url", {"url" => "ftp://127.0.0.1:#{port}/file.txt", "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("Request failed: <urlopen error 550 Failed to open file.>")
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end
end

# Issue 981 (adrianlut.intel_sgx_sdk): the role's get_url against
# https://download.01.org was rejected on the certificate, and krikri reported
# OpenSSL's own handshake error ("SSL_connect: error:0A000086:SSL routines::
# certificate verify failed") where Ansible reports CPython's ssl-module text
# naming WHY the certificate was rejected - in that run "unable to get local
# issuer certificate", i.e. a chain problem, not a name problem. The same
# failure result also rendered dest's mode as "1777" against Ansible's
# "01777", both visible in the task's fatal line.
describe "get_url plugin certificate rejections" do
  it "rewords a rejected certificate chain as CPython's ssl module does" do
    port = start_tls_server
    dest = File.tempname("get-url-spec")

    result = PluginSpecHelper.run("get_url", {"url" => "https://127.0.0.1:#{port}/file.txt", "dest" => dest})

    result["failed"].as_bool.must_equal(true)
    # libcrypto's own text for X509_V_ERR_DEPTH_ZERO_SELF_SIGNED_CERT, which
    # is word for word the reason part CPython prints (live-verified vs
    # ansible-core 2.21.6: "certificate verify failed: self-signed
    # certificate").
    result["msg"].as_s.must_equal(
      "Request failed: <urlopen error [SSL: CERTIFICATE_VERIFY_FAILED] certificate verify failed: self-signed certificate (_ssl.c:1147)>")
    File.exists?(dest).must_equal(false)
  ensure
    File.delete(dest) if dest && File.exists?(dest)
  end

  it "renders a failing dest directory's mode as basic.py's '0%03o' octal" do
    dest_dir = PluginSpecHelper.tmp_path("geturl-sticky-#{Random::Secure.hex(4)}")
    Dir.mkdir(dest_dir)
    File.chmod(dest_dir, 0o1777)
    closed_server = TCPServer.new("127.0.0.1", 0)
    closed_port = closed_server.local_address.port
    closed_server.close

    result = PluginSpecHelper.run("get_url", {"url" => "http://127.0.0.1:#{closed_port}/x", "dest" => dest_dir})

    result["failed"].as_bool.must_equal(true)
    result["dest"].as_s.must_equal(dest_dir)
    result["state"].as_s.must_equal("directory")
    # Ansible's add_path_info renders '0%03o' of the permission bits, so a
    # sticky directory reports "01777" - not the stat module's "%04o"
    # rendering of the same bits, which is "1777" (live-verified vs
    # ansible-core 2.21.6).
    result["mode"].as_s.must_equal("01777")
  ensure
    FileUtils.rm_rf(dest_dir) if dest_dir && Dir.exists?(dest_dir)
  end
end
