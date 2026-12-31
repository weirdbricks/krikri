require "../minitest_helper"
require "../../src/krikri/plugin_helpers/github_api"
require "http/server"

private alias GithubApi = Krikri::PluginHelpers::GithubApi

# Specs for the GithubApi helper (github_release_install, issue #3790).
# Each example runs against its OWN local HTTP::Server stub (the
# established harness pattern - see test/integration/get_url_test.cr),
# so examples stay parallel-safe: the stub records every request's path
# and headers in a per-test mutex-guarded list, and no two examples share
# state.

private STUB_TOKEN = "stub-token-value"

private RELEASE_JSON = %({"tag_name":"v1.2.3","name":"Release v1.2.3","draft":false,"prerelease":false,"assets":[{"name":"app.tar.gz","browser_download_url":"https://example.invalid/app.tar.gz"}]})

private NOT_FOUND_JSON = %({"message":"Not Found","documentation_url":"https://docs.github.com/rest/releases/releases#get-a-release-from-a-tag-name","status":"404"})

private RATE_LIMIT_JSON = %({"message":"API rate limit exceeded for 203.0.113.7.","documentation_url":"https://docs.github.com/rest#rate-limiting","status":"403"})

# A per-test stub server: records (path, headers) per request and
# serves the routes the specs need. bind_unused_port + spawn + a
# Fiber.yield is the harness's established startup (get_url_test.cr),
# the yield letting the listen fiber reach accept() before the first
# request connects.
private class GithubApiStub
  record Hit, path : String, headers : HTTP::Headers

  getter base : String
  @hits = [] of Hit
  @hits_mutex = Mutex.new

  def initialize
    @server = HTTP::Server.new do |context|
      # Record the hit BEFORE responding, so once the caller's request
      # has returned, its hit is visible to #hits. Mutex-guarded (not a
      # Channel#send): an unbuffered send would block the handler fiber
      # until the test drained it, deadlocking against the very request
      # that drain follows.
      @hits_mutex.synchronize do
        @hits << Hit.new(context.request.path, context.request.headers)
      end
      respond(context)
    end
    address = @server.bind_unused_port
    spawn { @server.listen }
    Fiber.yield
    @base = "http://#{address}"
  end

  def close : Nil
    @server.close
  end

  # Every request recorded so far, in order.
  def hits : Array(Hit)
    @hits_mutex.synchronize { @hits.dup }
  end

  private def respond(context : HTTP::Server::Context)
    case context.request.path
    when "/repos/o/r/releases/latest"
      send_json(context, 200, RELEASE_JSON)
    when "/repos/o/r/releases/tags/nope"
      send_json(context, 404, NOT_FOUND_JSON)
    when "/repos/o/r/releases"
      # Rate-limited: the fields the plugin must surface verbatim.
      context.response.status_code = 403
      context.response.headers["Content-Type"] = "application/json; charset=utf-8"
      context.response.headers["X-RateLimit-Limit"] = "60"
      context.response.headers["X-RateLimit-Remaining"] = "0"
      context.response.headers["Retry-After"] = "58"
      context.response.headers["Content-Length"] = RATE_LIMIT_JSON.bytesize.to_s
      context.response.print(RATE_LIMIT_JSON)
    when "/redirect-start"
      context.response.status_code = 302
      context.response.headers["Location"] = "/redirect-target"
    when "/redirect-target"
      send_json(context, 200, %({"final":"target"}))
    else
      send_json(context, 404, NOT_FOUND_JSON)
    end
  end

  private def send_json(context : HTTP::Server::Context, status : Int32, body : String)
    context.response.status_code = status
    context.response.headers["Content-Type"] = "application/json; charset=utf-8"
    context.response.headers["Content-Length"] = body.bytesize.to_s
    context.response.print(body)
  end
end

describe "GithubApi GitHub REST JSON GET helper (github_release_install, issue #3790)" do
  it "exposes status, headers and parsed JSON for a 2xx response" do
    stub = GithubApiStub.new
    begin
      response = GithubApi.get(stub.base, GithubApi.latest_release_path("o", "r"))
      response.success?.must_equal true
      response.status_code.must_equal 200
      response.headers["Content-Type"]?.must_equal "application/json; charset=utf-8"
      response.json["tag_name"].as_s.must_equal "v1.2.3"
      response.json["assets"][0]["name"].as_s.must_equal "app.tar.gz"
    ensure
      stub.close
    end
  end

  it "returns status and GitHub-style error JSON for a 404" do
    stub = GithubApiStub.new
    begin
      response = GithubApi.get(stub.base, GithubApi.release_by_tag_path("o", "r", "nope"))
      response.success?.must_equal false
      response.status_code.must_equal 404
      response.json["message"].as_s.must_equal "Not Found"
      response.body.includes?("documentation_url").must_equal true
    ensure
      stub.close
    end
  end

  it "surfaces x-ratelimit-remaining and retry-after on a 403" do
    stub = GithubApiStub.new
    begin
      response = GithubApi.get(stub.base, GithubApi.releases_path("o", "r"))
      response.success?.must_equal false
      response.status_code.must_equal 403
      response.headers["x-ratelimit-remaining"]?.must_equal "0"
      response.headers["retry-after"]?.must_equal "58"
      response.json["message"].as_s.must_equal "API rate limit exceeded for 203.0.113.7."
    ensure
      stub.close
    end
  end

  it "sends User-Agent, Accept and the Bearer token when a token is given" do
    stub = GithubApiStub.new
    begin
      GithubApi.get(stub.base, GithubApi.latest_release_path("o", "r"), token: STUB_TOKEN)
      hits = stub.hits
      hits.size.must_equal 1
      hit = hits.first
      hit.headers["User-Agent"]?.must_equal "ansible-httpget"
      hit.headers["Accept"]?.must_equal "application/vnd.github+json"
      hit.headers["Authorization"]?.must_equal "Bearer #{STUB_TOKEN}"
    ensure
      stub.close
    end
  end

  it "sends no Authorization header when no token is given" do
    stub = GithubApiStub.new
    begin
      GithubApi.get(stub.base, GithubApi.latest_release_path("o", "r"))
      hit = stub.hits.first
      hit.headers["Authorization"]?.must_be_nil
      hit.headers["User-Agent"]?.must_equal "ansible-httpget"
    ensure
      stub.close
    end
  end

  it "follows a 302 hop and strips the Authorization header there" do
    stub = GithubApiStub.new
    begin
      response = GithubApi.get(stub.base, "/redirect-start", token: STUB_TOKEN)
      response.status_code.must_equal 200
      response.json["final"].as_s.must_equal "target"

      hits = stub.hits
      hits.size.must_equal 2
      hits[0].path.must_equal "/redirect-start"
      hits[0].headers["Authorization"]?.must_equal "Bearer #{STUB_TOKEN}"
      hits[1].path.must_equal "/redirect-target"
      hits[1].headers["Authorization"]?.must_be_nil
      # The rest of the header set still rides on the hop.
      hits[1].headers["User-Agent"]?.must_equal "ansible-httpget"
      hits[1].headers["Accept"]?.must_equal "application/vnd.github+json"
    ensure
      stub.close
    end
  end

  it "routes the request under the overridden base URL" do
    stub = GithubApiStub.new
    begin
      response = GithubApi.get(stub.base, GithubApi.latest_release_path("o", "r"))
      response.json["tag_name"].as_s.must_equal "v1.2.3"
      stub.hits.first.path.must_equal "/repos/o/r/releases/latest"

      # A base with a trailing slash joins to the same request.
      GithubApi.get("#{stub.base}/", GithubApi.releases_path("o", "r"))
      stub.hits.last.path.must_equal "/repos/o/r/releases"
    ensure
      stub.close
    end
  end

  it "builds the three endpoint paths and URL-encodes the tag" do
    GithubApi.latest_release_path("o", "r").must_equal "/repos/o/r/releases/latest"
    GithubApi.release_by_tag_path("o", "r", "v1.2.3").must_equal "/repos/o/r/releases/tags/v1.2.3"
    GithubApi.release_by_tag_path("o", "r", "release/2026+v1").must_equal "/repos/o/r/releases/tags/release%2F2026%2Bv1"
    GithubApi.releases_path("o", "r").must_equal "/repos/o/r/releases?per_page=100"
  end

  it "never leaks the token into connection-failure messages" do
    port = begin
      server = HTTP::Server.new { }
      address = server.bind_unused_port
      server.close
      address.port
    end
    error = assert_raises(GithubApi::Error) do
      GithubApi.get("http://127.0.0.1:#{port}", GithubApi.latest_release_path("o", "r"), token: STUB_TOKEN)
    end
    message = error.message.to_s
    message.includes?(STUB_TOKEN).must_equal false
    message.includes?("127.0.0.1").must_equal true
  end
end
