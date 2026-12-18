require "../../src/krikri/plugin_helpers/fetch_url_failure"
require "../../src/krikri/plugin_helpers/http_download"
require "../minitest_helper"

# fetch_url's `timeout=10` (urls.py's own default) and the two messages it can
# become. The wordings were live-verified against ansible-core 2.21.6 behind two
# servers: one that accepts and answers nothing for 10 seconds (get_url:
# `elapsed: 10`, msg "Connection failure: timed out"), and an unresolvable peer
# (`Request failed: <urlopen error timed out>`). urllib raises the timeout out
# of a socket that never connected, so it lands in the URLError branch; once
# connected the read's timeout is an OSError, worded by the socket underneath
# ("The read operation timed out" over ssl, "timed out" over plain http).
#
# The curl-based key fetches (rpm_key, apt_key) reproduce that bound and those
# messages through these helpers rather than each carrying its own copy.
describe "fetch_url timeout wording" do
  it "words a connect timeout as urllib's URLError branch" do
    Krikri::PluginHelpers::FetchUrlFailure.timeout_info_msg("https", connected: false)
      .must_equal("Request failed: <urlopen error timed out>")
  end

  it "words a read timeout by the socket the read used" do
    Krikri::PluginHelpers::FetchUrlFailure.timeout_info_msg("https", connected: true)
      .must_equal("Connection failure: The read operation timed out")
    Krikri::PluginHelpers::FetchUrlFailure.timeout_info_msg("HTTPS", connected: true)
      .must_equal("Connection failure: The read operation timed out")
    Krikri::PluginHelpers::FetchUrlFailure.timeout_info_msg("http", connected: true)
      .must_equal("Connection failure: timed out")
  end

  it "is the one wording HTTPDownload's own timeouts use" do
    Krikri::PluginHelpers::HTTPDownload.read_timeout_reason("https")
      .must_equal("The read operation timed out")
    Krikri::PluginHelpers::HTTPDownload.read_timeout_reason("http").must_equal("timed out")
  end

  it "maps only curl's exit 28 to a timeout, by whether the peer ever connected" do
    failure = Krikri::PluginHelpers::FetchUrlFailure
    failure.curl_timeout_info_msg(28, 0.0123, "http").must_equal("Connection failure: timed out")
    failure.curl_timeout_info_msg(28, 0.0, "http").must_equal("Request failed: <urlopen error timed out>")
    # Anything but a timeout keeps the caller's own message.
    failure.curl_timeout_info_msg(22, 0.0123, "http").must_be_nil
    failure.curl_timeout_info_msg(7, 0.0, "https").must_be_nil
  end

  it "asks curl for urlopen's 10 second bound on the connect and on the transfer" do
    args = Krikri::PluginHelpers::FetchUrlFailure.curl_timeout_args
    Krikri::PluginHelpers::FetchUrlFailure::TIMEOUT_SECONDS.must_equal(10)
    args.must_equal("--connect-timeout 10 --speed-limit 1 --speed-time 10")
    Krikri::PluginHelpers::FetchUrlFailure::CURL_TIME_CONNECT_FIELD.must_equal("%{time_connect}")
  end

  it "words a TLS handshake failure (curl exit 35) with the target python, else urllib's reset errno" do
    failure = Krikri::PluginHelpers::FetchUrlFailure
    probing = ->(_cmd : String, _timeout : Int32) do
      {exit_code: 0, stdout: "<urlopen error [SSL: UNEXPECTED_EOF_WHILE_READING] EOF occurred in violation of protocol (_ssl.c:1029)>", stderr: ""}
    end
    failure.curl_tls_connect_error(35, "https://example.test/key", "", ["python3"], probing)
      .must_equal("<urlopen error [SSL: UNEXPECTED_EOF_WHILE_READING] EOF occurred in violation of protocol (_ssl.c:1029)>")

    no_probe = ->(_cmd : String, _timeout : Int32) { {exit_code: 1, stdout: "", stderr: ""} }
    failure.curl_tls_connect_error(35, "https://example.test/key", "curl: (35) Recv failure: Connection reset by peer", ["python3"], no_probe)
      .must_equal("<urlopen error [Errno 104] Connection reset by peer>")
    failure.curl_tls_connect_error(56, "https://example.test/key", "", ["python3"], probing).must_be_nil
  end
end

describe "curl -w line parsing" do
  it "reads the status code and the connect time" do
    parsed = Krikri::PluginHelpers::FetchUrlFailure.parse_write_out("404 0.002145\n")
    parsed.code.must_equal(404)
    parsed.time_connect.must_be_close_to(0.002145, 1e-9)
    parsed.rest.must_equal("")
  end

  it "keeps whatever the caller asked for after them" do
    parsed = Krikri::PluginHelpers::FetchUrlFailure.parse_write_out("302 0.003100 http://example.test/key.asc")
    parsed.code.must_equal(302)
    parsed.rest.must_equal("http://example.test/key.asc")
  end

  it "reads a timed-out transfer's 000 and its connect time" do
    parsed = Krikri::PluginHelpers::FetchUrlFailure.parse_write_out("000 10.020000")
    parsed.code.must_equal(0)
    parsed.time_connect.must_equal(10.02)
  end

  # A curl that died before printing anything (a test double, or an exit before
  # the transfer began) reads as "never connected", whose message does not
  # depend on the URL's scheme.
  it "treats an empty -w line as a transfer that never connected" do
    parsed = Krikri::PluginHelpers::FetchUrlFailure.parse_write_out("")
    parsed.code.must_be_nil
    parsed.time_connect.must_equal(0.0)
    parsed.rest.must_equal("")
  end
end
