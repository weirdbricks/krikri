require "../minitest_helper"
require "http/server"
require "../../src/krikri/variable_substitutor/expression_evaluator"
require "../../src/krikri/krikri_jinja_filters"

# A tiny local HTTP server (same pattern as get_url_spec.cr) serving a
# small multi-line checksums-style file plus a redirect, since
# Ansible's own lookup('url', ...) usage (cloudalchemy.prometheus's
# checksum-pinning idiom) is exercised against URLs that redirect in
# practice (GitHub release assets 302 to a signed CDN URL).
URL_LOOKUP_BODY = "line one\nline two\nline three\n"

# split_lines=False's raw-body fixture: blank lines and leading/trailing
# whitespace that the default stripped/blank-rejected line handling
# destroys but Ansible's own split_lines=False returns byte-for-byte.
URL_LOOKUP_RAW_BODY = "  line one\n\nline two\n   \nline three\n"

URL_LOOKUP_TEST_SERVER = HTTP::Server.new do |context|
  case context.request.path
  when "/lines.txt"
    context.response.status_code = 200
    context.response.print(URL_LOOKUP_BODY)
  when "/raw.txt"
    context.response.status_code = 200
    context.response.print(URL_LOOKUP_RAW_BODY)
  when "/redirect.txt"
    context.response.status_code = 302
    context.response.headers["Location"] = "/lines.txt"
  when "/loop"
    context.response.status_code = 302
    context.response.headers["Location"] = "/loop"
  when "/to-missing"
    context.response.status_code = 302
    context.response.headers["Location"] = "/missing.txt"
  else
    # /hop/N redirects N times (302 each hop) before answering 200.
    hops = context.request.path.starts_with?("/hop/") ? context.request.path[5..].to_i? : nil
    if hops == 0
      context.response.status_code = 200
      context.response.print("final line\n")
    elsif hops
      context.response.status_code = 302
      context.response.headers["Location"] = "/hop/#{hops - 1}"
    else
      context.response.status_code = 404
    end
  end
end
URL_LOOKUP_TEST_ADDRESS = URL_LOOKUP_TEST_SERVER.bind_unused_port
spawn { URL_LOOKUP_TEST_SERVER.listen }
Fiber.yield

URL_LOOKUP_BASE = "http://#{URL_LOOKUP_TEST_ADDRESS}"

describe "lookup('url', ...)" do
  it "fetches a URL and returns its non-blank lines as a list" do
    # Real bug found benchmarking cloudalchemy.prometheus's own
    # checksum-pinning idiom: `lookup('url', '.../sha256sums.txt',
    # wantlist=True) | list`, then looping over each line looking for
    # the right architecture's checksum. lookup('url', ...) was entirely
    # unimplemented before - always "undefined".
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    result = evaluator.evaluate(%(query('url', '#{URL_LOOKUP_BASE}/lines.txt')))
    JSON.parse(result).as_a.map(&.as_s).must_equal(["line one", "line two", "line three"])
  end

  it "follows a redirect, matching how GitHub serves release assets" do
    # Crystal's HTTP::Client.get doesn't follow redirects on its own -
    # the very first real call this lookup was tested against (a GitHub
    # release URL) returned an empty 302 body instead of the checksums
    # file.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    result = evaluator.evaluate(%(query('url', '#{URL_LOOKUP_BASE}/redirect.txt')))
    JSON.parse(result).as_a.map(&.as_s).must_equal(["line one", "line two", "line three"])
  end

  it "supports a `+`-concatenated URL expression, Ansible's own idiom for versioned release URLs" do
    v = Hash(String, JSON::Any).new
    v["path"] = JSON::Any.new("lines.txt")
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    result = evaluator.evaluate(%(query('url', '#{URL_LOOKUP_BASE}/' + path)))
    JSON.parse(result).as_a.map(&.as_s).must_equal(["line one", "line two", "line three"])
  end

  it "returns a plain comma-joined string, not a JSON array, when wantlist=True is NOT given" do
    # Real bug found benchmarking robertdebock.kubectl (round 109):
    # `kubectl_url: ".../release/{{ lookup('url', kubectl_version_url)
    # }}/bin/linux/amd64/kubectl"` (the role's own vars/main.yml) calls
    # lookup('url', ...) with no wantlist=True at all - Ansible's
    # own lookup() Jinja function only returns a real LIST when the
    # call site explicitly passes wantlist=True, otherwise it
    # comma-joins the plugin's own (always-list) result into a plain
    # STRING. This always returned the JSON-array form unconditionally,
    # so the literal text `["v1.31.0"]` got spliced into the URL
    # instead of the plain string `v1.31.0`, a 404.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    result = evaluator.evaluate(%(lookup('url', '#{URL_LOOKUP_BASE}/lines.txt')))
    result.must_equal("line one,line two,line three")
  end

  it "returns the default comma-joined splitlines for a ragged body" do
    # The default (split_lines absent => True) behavior: unmodified
    # splitlines, including blank lines and surrounding whitespace
    # (live-verified against ansible-core 2.21.6), comma-joined.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    result = evaluator.evaluate(%(lookup('url', '#{URL_LOOKUP_BASE}/raw.txt')))
    result.must_equal("  line one,,line two,   ,line three")
  end

  it "returns the whole raw body as one untouched string with split_lines=False" do
    # Real bug found benchmarking diodonfrost.puppet_agent:
    # `apt_key: data: "{{ lookup('url', item, split_lines=False) }}"`
    # - Ansible's own url lookup with split_lines=False returns the
    # WHOLE response body as ONE untouched string (no strip, no line
    # splitting, newlines preserved), but this always split into
    # stripped non-blank lines and comma-joined them, so the PGP armor
    # arrived comma-joined and apt_key failed with "Unable to extract
    # key from ..." instead of Ansible's behavior.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    result = evaluator.evaluate(%(lookup('url', '#{URL_LOOKUP_BASE}/raw.txt', split_lines=False)))
    result.must_equal(URL_LOOKUP_RAW_BODY)
  end

  it "returns the whole raw body as one element with split_lines=False under query()" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    result = evaluator.evaluate(%(query('url', '#{URL_LOOKUP_BASE}/raw.txt', split_lines=False)))
    JSON.parse(result).as_a.map(&.as_s).must_equal([URL_LOOKUP_RAW_BODY])
  end

  it "returns the whole raw file body untouched with split_lines=False for file://" do
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    path = File.tempfile("url_lookup_raw")
    path.print(URL_LOOKUP_RAW_BODY)
    path.close
    begin
      result = evaluator.evaluate(%(lookup('url', 'file://#{path.path}', split_lines=False)))
      result.must_equal(URL_LOOKUP_RAW_BODY)
    ensure
      File.delete(path.path)
    end
  end

  it "raises on a 404, matching Ansible's own url lookup plugin" do
    # Real bug found benchmarking buluma.victoriametrics (round 157): a
    # stale `victoriametrics_version` default whose GitHub release
    # checksums file has since been removed (404). ansible-playbook
    # fails the whole enclosing set_fact: task right at the lookup
    # ("The lookup plugin 'url' failed: Received HTTP error for <url>:
    # HTTP Error 404: Not Found") - this previously degraded silently
    # to "undefined" instead (this spec's own prior assertion, written
    # without live verification against Ansible), letting
    # execution continue into a `with_items:` loop over a single bogus
    # "undefined" item and only fail several tasks later for an
    # unrelated reason - a real ok=/skipped= recap divergence from
    # Ansible even though both engines ultimately failed the
    # broken-upstream role overall.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    assert_raises_message(Exception, /HTTP Error 404/) do
      evaluator.evaluate(%(lookup('url', '#{URL_LOOKUP_BASE}/missing.txt', wantlist=True)))
    end
  end

  it "words the 404 error exactly as ansible-playbook does, with no space before the first colon" do
    # issue #977 (thoth-station.metrics_exporter): ansible-playbook 2.21.6
    # renders "Received HTTP error for <url>: HTTP Error 404: Not Found" -
    # url.py's own message carries no trailing space and ansible's
    # error-detail rendering appends the chained urllib HTTPError after a
    # bare ": ". This engine's message used " : " there, a byte-level
    # output diff against Ansible for the same broken-upstream lookup.
    v = Hash(String, JSON::Any).new
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(v)
    ex = assert_raises(Exception) do
      evaluator.evaluate(%(lookup('url', '#{URL_LOOKUP_BASE}/missing.txt', wantlist=True)))
    end
    ex.message.to_s.must_equal(
      "The lookup plugin 'url' failed: Received HTTP error for #{URL_LOOKUP_BASE}/missing.txt: HTTP Error 404: Not Found")
  end
end

describe "Krikri::VariableSubstitutor::JinjaRenderer engine lookup('url', ...)" do
  it "returns the whole raw body as one untouched string with split_lines=False" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    renderer.render(%({{ lookup('url', '#{URL_LOOKUP_BASE}/raw.txt', split_lines=False) }})).must_equal(URL_LOOKUP_RAW_BODY)
  end

  it "still comma-joins splitlines by default on the engine path" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    renderer.render(%({{ lookup('url', '#{URL_LOOKUP_BASE}/raw.txt') }})).must_equal("  line one,,line two,   ,line three")
  end

  it "fails the lookup on a 404 with real's wording instead of returning nil (issue #3399)" do
    # fetch_url_lines' whole-body rescue swallowed the HTTP-error
    # raise, so the engine arm answered nil where ansible-core fails
    # the task ("Received HTTP error for <url>: HTTP Error 404: ...",
    # live-verified against 2.21.6 passing through the same wording
    # the hand-rolled arm raises).
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    assert_raises_message(Exception, "Received HTTP error for #{URL_LOOKUP_BASE}/missing.txt") do
      renderer.evaluate_value!(%(lookup('url', '#{URL_LOOKUP_BASE}/missing.txt')))
    end
  end

  it "fails the lookup on a connection failure with urllib's wording (issue #3399)" do
    # A port with nothing listening: real fails with
    # "Failed lookup url for <url>: <urlopen error [Errno 111] Connection refused>"
    # (live-verified against 2.21.6), this arm used to answer nil.
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    assert_raises_message(Exception, /Failed lookup url for http:\/\/127\.0\.0\.1:\d+\/x\.txt: <urlopen error \[Errno 111\] Connection refused>/) do
      renderer.evaluate_value!("lookup('url', 'http://127.0.0.1:1/x.txt')")
    end
  end

  it "fails the lookup on a missing file:// target with the chained error (issue #3399)" do
    # The file: branch already raised this LookupError before the
    # bare rescue swallowed it; real's wording carries urllib's
    # ENOENT after the "Failed lookup url for" prefix.
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    ex = assert_raises(Exception) do
      renderer.evaluate_value!("lookup('url', 'file:///nonexistent/krikri-3399-missing.txt')")
    end
    ex.message.to_s.must_include("Failed lookup url for file:///nonexistent/krikri-3399-missing.txt:")
    ex.message.to_s.must_include("No such file or directory")
  end

  it "wraps the raw body as a one-element list with query(..., split_lines=False, wantlist=True)" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    renderer.evaluate_value!(%(query('url', '#{URL_LOOKUP_BASE}/raw.txt', split_lines=False, wantlist=True))).not_nil!.as_a.map(&.as_s).must_equal([URL_LOOKUP_RAW_BODY]) # ameba:disable Lint/NotNil
  end
end

# Ansible's url lookup, through both engines (issue #3517): the redirect
# budget (urllib's 10 hops, 4 visits to one URL), the wording of a refused
# redirect, the term named in a failure after a redirect, and a refused
# connection, which fails the task rather than answering "undefined".
URL_LOOPING_REDIRECT_WORDING = "The HTTP server returned a redirect error that would lead to an infinite loop.\n" \
                               "The last 30x error message was:\nFound"

describe "lookup('url', ...) redirect budget and failure wording (issue #3517)" do
  it "follows ten redirects and refuses the eleventh with urllib's infinite-loop wording" do
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    evaluator.evaluate(%(lookup('url', '#{URL_LOOKUP_BASE}/hop/10'))).must_equal("final line")

    ex = assert_raises(Exception) do
      evaluator.evaluate(%(lookup('url', '#{URL_LOOKUP_BASE}/hop/11')))
    end
    ex.message.to_s.must_equal(
      "The lookup plugin 'url' failed: Received HTTP error for #{URL_LOOKUP_BASE}/hop/11: " \
      "HTTP Error 302: #{URL_LOOPING_REDIRECT_WORDING}")
  end

  it "refuses a URL that redirects back to itself after four repeats" do
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    ex = assert_raises(Exception) do
      evaluator.evaluate(%(lookup('url', '#{URL_LOOKUP_BASE}/loop')))
    end
    ex.message.to_s.must_equal(
      "The lookup plugin 'url' failed: Received HTTP error for #{URL_LOOKUP_BASE}/loop: " \
      "HTTP Error 302: #{URL_LOOPING_REDIRECT_WORDING}")
  end

  it "names the URL the user wrote, not the redirect target, when the target answers 404" do
    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    ex = assert_raises(Exception) do
      evaluator.evaluate(%(lookup('url', '#{URL_LOOKUP_BASE}/to-missing')))
    end
    ex.message.to_s.must_equal(
      "The lookup plugin 'url' failed: Received HTTP error for #{URL_LOOKUP_BASE}/to-missing: HTTP Error 404: Not Found")
  end

  it "applies the same redirect budget on the engine arm" do
    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    renderer.evaluate_value!(%(lookup('url', '#{URL_LOOKUP_BASE}/hop/10'))).not_nil!.as_s.must_equal("final line") # ameba:disable Lint/NotNil
    ex = assert_raises(Exception) do
      renderer.evaluate_value!(%(lookup('url', '#{URL_LOOKUP_BASE}/hop/11')))
    end
    ex.message.to_s.must_include("Received HTTP error for #{URL_LOOKUP_BASE}/hop/11: HTTP Error 302: The HTTP server returned a redirect error")
  end

  it "fails both arms on a refused connection with urllib's wording, never answering undefined" do
    closed = TCPServer.new("127.0.0.1", 0)
    port = closed.local_address.port
    closed.close
    term = "http://127.0.0.1:#{port}/x.txt"
    expected = "The lookup plugin 'url' failed: Failed lookup url for #{term}: <urlopen error [Errno 111] Connection refused>"

    evaluator = Krikri::VariableSubstitutor::ExpressionEvaluator.new(Hash(String, JSON::Any).new)
    ex = assert_raises(Exception) { evaluator.evaluate(%(lookup('url', '#{term}'))) }
    ex.message.to_s.must_equal(expected)

    renderer = Krikri::VariableSubstitutor::JinjaRenderer.new({} of String => JSON::Any)
    ex = assert_raises(Exception) { renderer.evaluate_value!(%(lookup('url', '#{term}'))) }
    ex.message.to_s.must_include("Failed lookup url for #{term}: <urlopen error [Errno 111] Connection refused>")
  end
end
