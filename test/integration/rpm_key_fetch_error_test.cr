require "../minitest_helper"
require "http/server"

# Issue #339 (derjd.podman, Rocky): rpm_key's `failed to fetch key at <url>
# , error was: <err>` message. Real rpm_key fetches through fetch_url, so an
# HTTP error status reports urllib's "HTTP Error <code>: <reason phrase>"
# (no trailing newline), not the text of whatever curl printed - which is
# what the old bare-curl plumbing surfaced ("curl: (22) The requested URL
# returned error: 404"). The local server stands in for the unreachable key
# URL; 404 is the one failure whose whole message is fully determined here.
# A fake `rpm` sits first on the plugin's own PATH so the module's `command
# -v rpm` precondition passes without any RPM database on this host - the
# fetch failure fires before rpm/gpg are ever asked for key material.
describe "rpm_key URL fetch failure message (issue #339)" do
  it "reports an HTTP error status in fetch_url's urllib wording" do
    server = HTTP::Server.new do |context|
      context.response.status_code = 404
    end
    address = server.bind_tcp("127.0.0.1", 0)
    done = Channel(Nil).new
    spawn do
      server.listen
      done.send(nil)
    end
    url = "http://127.0.0.1:#{address.port}/krikri-issue-339.noarch.rpm.key"

    shim = PluginSpecHelper.tmp_path("rpm-key-fetch-shim-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(shim)
    rpm = File.join(shim, "rpm")
    File.write(rpm, "#!/bin/sh\nexit 0\n")
    File.chmod(rpm, 0o755)
    rpmkeys = File.join(shim, "rpmkeys")
    File.write(rpmkeys, "#!/bin/sh\nexit 0\n")
    File.chmod(rpmkeys, 0o755)

    begin
      result = PluginSpecHelper.run("rpm_key", {"key" => url, "state" => "present"},
        env: {"PATH" => "#{shim}:#{ENV["PATH"]?}"})
      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("failed to fetch key at #{url} , error was: HTTP Error 404: Not Found")
    ensure
      server.close
      done.receive
      FileUtils.rm_r(shim)
    end
  end

  it "reports a refused connect in fetch_url's URLError wording" do
    # Nothing ever listens on this bound-then-closed port; fetch_url covers
    # a connect failure in its URLError branch, whose msg is urllib's
    # "<urlopen error [Errno 111] Connection refused>" (issue #821,
    # alvistack.mitmproxy) - not the text of whatever curl printed, whose
    # wording varies by curl version and never carries the errno. The
    # branch mapped above is exit 22 (HTTP >= 400) only.
    socket = TCPServer.new("127.0.0.1", 0)
    port = socket.local_address.port
    socket.close

    shim = PluginSpecHelper.tmp_path("rpm-key-fetch-shim2-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(shim)
    rpm = File.join(shim, "rpm")
    File.write(rpm, "#!/bin/sh\nexit 0\n")
    File.chmod(rpm, 0o755)
    rpmkeys = File.join(shim, "rpmkeys")
    File.write(rpmkeys, "#!/bin/sh\nexit 0\n")
    File.chmod(rpmkeys, 0o755)

    begin
      url = "http://127.0.0.1:#{port}/closed.key"
      result = PluginSpecHelper.run("rpm_key",
        {"key" => url, "state" => "present"},
        env: {"PATH" => "#{shim}:#{ENV["PATH"]?}"})
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("failed to fetch key at #{url} , error was: Request failed: <urlopen error [Errno 111] Connection refused>")
    ensure
      FileUtils.rm_r(shim)
    end
  end

  it "reports an unresolvable key hostname in fetch_url's gaierror wording" do
    # Same URLError branch, DNS side: getaddrinfo's EAI_* pseudo-errno and
    # gai_strerror text ride inside "<urlopen error ...>" (live-verified vs
    # ansible-core 2.19.11: "[Errno -2] Name or service not known"). The
    # .invalid TLD never resolves, but which EAI code a resolver-less
    # environment reports differs, so only the shape is asserted.
    shim = PluginSpecHelper.tmp_path("rpm-key-fetch-shim3-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(shim)
    rpm = File.join(shim, "rpm")
    File.write(rpm, "#!/bin/sh\nexit 0\n")
    File.chmod(rpm, 0o755)
    rpmkeys = File.join(shim, "rpmkeys")
    File.write(rpmkeys, "#!/bin/sh\nexit 0\n")
    File.chmod(rpmkeys, 0o755)

    begin
      url = "http://nonexistent-krikri-issue-821.invalid/no.key"
      result = PluginSpecHelper.run("rpm_key",
        {"key" => url, "state" => "present"},
        env: {"PATH" => "#{shim}:#{ENV["PATH"]?}"})
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_match(/\Afailed to fetch key at #{Regex.escape(url)} , error was: Request failed: <urlopen error \[Errno -\d+\] .+>\z/)
    ensure
      FileUtils.rm_r(shim)
    end
  end
end

# A fake `curl` fronted on PATH, for the timeout wording a real stall would need
# ten seconds to reach. `write_out` is whatever the plugin's own -w format would
# print; empty means curl died before the transfer started.
def with_rpm_key_curl_shim(write_out : String, stderr : String, exit_code : Int32, &)
  shim = PluginSpecHelper.tmp_path("rpm-key-curl-shim-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(shim)
  rpm = File.join(shim, "rpm")
  File.write(rpm, "#!/bin/sh\nexit 0\n")
  File.chmod(rpm, 0o755)
  rpmkeys = File.join(shim, "rpmkeys")
  File.write(rpmkeys, "#!/bin/sh\nexit 0\n")
  File.chmod(rpmkeys, 0o755)
  curl = File.join(shim, "curl")
  File.write(curl, <<-SH)
    #!/bin/sh
    printf '%s\\n' "#{write_out}"
    printf '%s\\n' "#{stderr}" >&2
    exit #{exit_code}
    SH
  File.chmod(curl, 0o755)

  begin
    yield shim
  ensure
    FileUtils.rm_r(shim)
  end
end

# Issue #2375 (deekayen.alremote, Rocky): real rpm_key fetches through
# fetch_url, so urlopen gives up after 10 seconds. The round's alertlogic key
# URL answered only after ~24s, so real ansible's task failed at the import -
# the rest of the role never ran - while krikri's curl, which carried no
# timeout at all, downloaded the key, imported it and reported `changed` for
# both the key and the agent install. The messages below are the two shapes
# urlopen's timeout takes, live-verified against ansible-core 2.21.6 (get_url
# against a server that never answers: msg "Connection failure: timed out",
# elapsed 10; against an unresolvable peer: "Request failed: <urlopen error
# timed out>").
describe "rpm_key URL fetch timeout (issue #2375)" do
  it "fails a key server that never answers at urlopen's 10 second bound" do
    # One listener that accepts and then answers nothing: urlopen's read
    # timeout and the curl speed check both abort at the same 10s.
    server = TCPServer.new("127.0.0.1", 0)
    port = server.local_address.port
    # The accepted sockets are held for the test's lifetime: letting one be
    # collected closes its fd, and curl would then see the peer hang up
    # instead of stalling.
    held = [] of TCPSocket
    spawn do
      while connection = server.accept?
        held << connection
      end
    end

    shim = PluginSpecHelper.tmp_path("rpm-key-timeout-shim-#{Random::Secure.hex(4)}")
    FileUtils.mkdir_p(shim)
    rpm = File.join(shim, "rpm")
    File.write(rpm, "#!/bin/sh\nexit 0\n")
    File.chmod(rpm, 0o755)
    rpmkeys = File.join(shim, "rpmkeys")
    File.write(rpmkeys, "#!/bin/sh\nexit 0\n")
    File.chmod(rpmkeys, 0o755)

    begin
      url = "http://127.0.0.1:#{port}/software/al-agent-pkg-key.asc"
      started = Time.instant
      result = PluginSpecHelper.run("rpm_key",
        {"key" => url, "state" => "present"},
        env: {"PATH" => "#{shim}:#{ENV["PATH"]?}"})
      elapsed = Time.instant - started

      result["failed"].as_bool.must_equal(true)
      result["changed"].as_bool.must_equal(false)
      result["msg"].as_s.must_equal("failed to fetch key at #{url} , error was: Connection failure: timed out")
      # It really was the 10s bound that fired, not an immediate failure and
      # not the kernel giving up much later.
      assert elapsed.total_seconds >= 9.0, "gave up after #{elapsed.total_seconds}s, not at urlopen's 10s bound"
      assert elapsed.total_seconds < 60.0, "took #{elapsed.total_seconds}s"
    ensure
      server.close
      FileUtils.rm_r(shim)
    end
  end

  it "words a stalled https read as urlopen's ssl timeout, not as a connect timeout" do
    with_rpm_key_curl_shim("000 0.012345", "curl: (28) Operation too slow.", 28) do |shim|
      url = "https://127.0.0.1:1/software/al-agent-pkg-key.asc"
      result = PluginSpecHelper.run("rpm_key",
        {"key" => url, "state" => "present"},
        env: {"PATH" => "#{shim}:#{ENV["PATH"]?}"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("failed to fetch key at #{url} , error was: Connection failure: The read operation timed out")
    end
  end

  it "words a timeout that never connected as urlopen's URLError" do
    with_rpm_key_curl_shim("000 0.000000", "curl: (28) Connection timed out.", 28) do |shim|
      url = "http://192.0.2.1/software/al-agent-pkg-key.asc"
      result = PluginSpecHelper.run("rpm_key",
        {"key" => url, "state" => "present"},
        env: {"PATH" => "#{shim}:#{ENV["PATH"]?}"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("failed to fetch key at #{url} , error was: Request failed: <urlopen error timed out>")
    end
  end

  it "words a TLS handshake reset (curl exit 35) through the shared urlopen probe" do
    # Second call site of the shared FetchUrlFailure TLS wording: rpm_key's
    # curl download must map exit 35 to fetch_url's URLError branch instead
    # of leaking curl's own "(35) Recv failure" stderr.
    with_rpm_key_curl_shim("", "curl: (35) Recv failure: Connection reset by peer", 35) do |shim|
      fake_python = File.join(shim, "python3")
      File.write(fake_python, <<-'SH')
        #!/bin/bash
        echo '<urlopen error [Errno 104] Connection reset by peer>'
        exit 0
        SH
      File.chmod(fake_python, 0o755)
      url = "https://127.0.0.1:1/software/al-agent-pkg-key.asc"
      result = PluginSpecHelper.run("rpm_key",
        {"key" => url, "state" => "present"},
        vars: {"ansible_python_interpreter" => fake_python},
        env: {"PATH" => "#{shim}:#{ENV["PATH"]?}"})

      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("failed to fetch key at #{url} , error was: Request failed: <urlopen error [Errno 104] Connection reset by peer>")
    end
  end
end

# Issue #1438 (Amazon Linux 2023): state=absent with a `key:` URL failed with
# "Failed to get keyid" while ansible reported ok/unchanged. Real rpm_key's
# RpmKey.__init__ downloads a `://` key to a temp file before it looks at
# state, so the key ID for an absent task comes from the fetched material too.
# The fakes below let the whole path run without an RPM database: the
# server body is a REAL armored key the plugin's packet parser reads
# in-process (the old fake-gpg shim is gone with the gpg shel-out), and
# `rpm` answers -q with that key's %{description} armor when
# KRIKRI_FAKE_RPM_INSTALLED is set (empty by default = nothing
# installed) and records --erase.
RPM_KEY_ABSENT_ARMOR = <<-KEY
-----BEGIN PGP PUBLIC KEY BLOCK-----

mDMEaxt1XRYJKwYBBAHaRw8BAQdAGfsflxkkXo6hgXTtI8aJ6uNlb9FH7lrdS4QT
Fm43Xbq0GVByb2JlIDxwcm9iZUBleGFtcGxlLmNvbT6IkAQTFgoAOBYhBEEYGifm
ZycbsVfbDjZ239qfoaGsBQJrG3VdAhsjBQsJCAcCBhUKCQgLAgQWAgMBAh4BAheA
AAoJEDZ239qfoaGseTkA/ixUv9RbrDeQE4mrQUoVLGYwk9kyy2gdVQ3stxhnHtnR
AQCxy7xBuLCCNWuw/TAmdDvG4rYEbQymc/I6Olj8FuDnCg==
=wyWz
-----END PGP PUBLIC KEY BLOCK-----
KEY

RPM_KEY_ABSENT_RPM_SHIM = <<-'SH'
#!/bin/sh
if [ "$1" = "--version" ]; then
  echo "RPM version 4.16.1.3"
  exit 0
fi
if [ "$1" = "-q" ]; then
  if [ -z "${KRIKRI_FAKE_RPM_INSTALLED:-}" ]; then
    exit 1
  fi
  case "$*" in
    *description*) printf '%s' "$KRIKRI_FAKE_RPM_INSTALLED" ;;
    *) echo "gpg-pubkey-9fa1a1ac-65f2a100" ;;
  esac
  exit 0
fi
if [ "$1" = "--erase" ] || [ "$1" = "--import" ]; then
  printf '%s\n' "$*" >> "${KRIKRI_FAKE_RPM_LOG:?}"
  exit 0
fi
exit 0
SH

# Runs the block with a key-serving local HTTP server and shims first on the
# plugin's PATH, yielding the key URL plus the rpm log path. The env
# carries the installed armor by default; merge an empty
# KRIKRI_FAKE_RPM_INSTALLED for the nothing-installed case.
def with_absent_url_key_env(&)
  server = HTTP::Server.new do |context|
    context.response.status_code = 200
    context.response.content_type = "text/plain"
    context.response.print(RPM_KEY_ABSENT_ARMOR)
  end
  address = server.bind_tcp("127.0.0.1", 0)
  listening = Channel(Nil).new
  spawn do
    server.listen
    listening.send(nil)
  end

  shim = PluginSpecHelper.tmp_path("rpm-key-absent-url-shim-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(shim)
  {"rpm" => RPM_KEY_ABSENT_RPM_SHIM, "rpmkeys" => "#!/bin/sh\nexit 0\n"}.each do |name, body|
    path = File.join(shim, name)
    File.write(path, body)
    File.chmod(path, 0o755)
  end
  rpm_log = PluginSpecHelper.tmp_path("rpm-key-absent-rpm-#{Random::Secure.hex(4)}.log")

  begin
    yield "http://127.0.0.1:#{address.port}/linux_signing_key.pub", rpm_log,
      {"PATH" => "#{shim}:#{ENV["PATH"]?}", "KRIKRI_FAKE_RPM_LOG" => rpm_log, "KRIKRI_FAKE_RPM_INSTALLED" => RPM_KEY_ABSENT_ARMOR}
  ensure
    server.close
    listening.receive
    FileUtils.rm_r(shim)
    File.delete?(rpm_log)
  end
end

describe "rpm_key state absent with a URL key (issue #1438)" do
  it "fetches the key and reports ok/unchanged when it is not imported" do
    with_absent_url_key_env do |url, rpm_log, env|
      # Nothing installed: the plain -q fails (no gpg-pubkey), so the
      # fetched key's ID matches nothing and the task is ok/unchanged.
      result = PluginSpecHelper.run("rpm_key", {"key" => url, "state" => "absent"},
        env: env.merge({"KRIKRI_FAKE_RPM_INSTALLED" => ""}))

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(false)
      # Ansible's success exits are bare exit_json(changed=...) - no msg key.
      result["msg"]?.must_be_nil
      # No erase ran: the key ID was derived from the downloaded file
      # (the fetched armor), never from the URL text.
      File.exists?(rpm_log).must_equal(false)
    end
  end

  it "erases the key when the fetched key is already imported" do
    with_absent_url_key_env do |url, rpm_log, env|
      result = PluginSpecHelper.run("rpm_key", {"key" => url, "state" => "absent"}, env: env)

      falsey?(result["failed"]?.try(&.as_bool)).must_equal(true)
      result["changed"].as_bool.must_equal(true)
      File.read(rpm_log).must_include("--erase --allmatches gpg-pubkey-9fa1a1ac")
    end
  end

  # fetch_key's is_pubkey gate: a 200 whose body is no PUBLIC KEY BLOCK
  # armor fails "Not a public key: <url>" before any parsing - the old
  # plugin went on to feed the bytes to gpg.
  it "refuses a 200 body that is not a public key" do
    server = HTTP::Server.new do |context|
      context.response.status_code = 200
      context.response.print("garbage no armor\n")
    end
    address = server.bind_tcp("127.0.0.1", 0)
    listening = Channel(Nil).new
    spawn do
      server.listen
      listening.send(nil)
    end
    url = "http://127.0.0.1:#{address.port}/krikri-issue-339.noarch.rpm.key"
    with_absent_url_key_env do |_url, _rpm_log, env|
      result = PluginSpecHelper.run("rpm_key", {"key" => url, "state" => "present"}, env: env)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("Not a public key: #{url}")
    end
    server.close
    listening.receive
  end

  it "masks credentials in a failed fetch's URL" do
    server = HTTP::Server.new do |context|
      context.response.status_code = 404
    end
    address = server.bind_tcp("127.0.0.1", 0)
    listening = Channel(Nil).new
    spawn do
      server.listen
      listening.send(nil)
    end
    with_absent_url_key_env do |_url, _rpm_log, env|
      url = "http://user:secret@127.0.0.1:#{address.port}/nope.asc"
      result = PluginSpecHelper.run("rpm_key", {"key" => url, "state" => "present"}, env: env)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal(
        "failed to fetch key at http://****:****@127.0.0.1:#{address.port}/nope.asc , error was: HTTP Error 404: Not Found")
    end
    server.close
    listening.receive
  end

  it "fails a 201 fetch with fetch_url's status!=200 gate" do
    server = HTTP::Server.new do |context|
      context.response.status_code = 201
      context.response.print(RPM_KEY_ABSENT_ARMOR)
    end
    address = server.bind_tcp("127.0.0.1", 0)
    listening = Channel(Nil).new
    spawn do
      server.listen
      listening.send(nil)
    end
    url = "http://127.0.0.1:#{address.port}/created"
    with_absent_url_key_env do |_url, _rpm_log, env|
      result = PluginSpecHelper.run("rpm_key", {"key" => url, "state" => "present"}, env: env)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("failed to fetch key at #{url} , error was: OK (#{RPM_KEY_ABSENT_ARMOR.bytesize} bytes)")
    end
    server.close
    listening.receive
  end
end

# fetch_url's status!=200 gate, http side: a bare redirect (3xx, no
# Location) reaches the module as an HTTPError - "HTTP Error 301: Moved
# Permanently" (live-verified on Rocky 9 / ansible 2.21.6).
describe "rpm_key URL redirect status" do
  it "reports a bare 301 in fetch_url's HTTPError wording" do
    server = HTTP::Server.new do |context|
      context.response.status_code = 301
    end
    address = server.bind_tcp("127.0.0.1", 0)
    listening = Channel(Nil).new
    spawn do
      server.listen
      listening.send(nil)
    end
    url = "http://127.0.0.1:#{address.port}/moved"
    with_absent_url_key_env do |_u, _l, env|
      result = PluginSpecHelper.run("rpm_key", {"key" => url, "state" => "present"}, env: env)
      result["failed"].as_bool.must_equal(true)
      result["msg"].as_s.must_equal("failed to fetch key at #{url} , error was: HTTP Error 301: Moved Permanently")
    end
    server.close
    listening.receive
  end
end
