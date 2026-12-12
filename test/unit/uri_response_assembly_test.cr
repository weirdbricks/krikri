require "../minitest_helper"
require "http/server"
require "json"

# ansible.builtin.uri's response assembly as ansible-core 2.21.6 builds it
# (issue #2598): the HTTPError leg vs the success leg, parse_content_type's
# json detection, urljoin'd Location, check_type_dict's headers conversion,
# uri.py's no_log sanitize_keys/remove_values pair, the creates: shape, the
# strict-UTF8 refusal and atomic_move's creation mode.
URI_RESULT_TEST_SERVER = HTTP::Server.new do |context|
  request = context.request
  response = context.response
  # Pinned so result assertions never depend on the wall clock.
  response.headers["Date"] = "Mon, 07 Dec 2026 00:00:00 GMT"
  response.headers["Server"] = "stub"
  case request.path
  when "/ok"
    response.content_type = "text/plain"
    response.print("ok-body")
  when "/missing"
    response.status_code = 404
    response.content_type = "text/plain"
    response.print("missing-body")
  when "/vendor"
    response.content_type = "application/vnd.api+json"
    response.print(%({"vendor": true}))
  when "/binary"
    response.content_type = "text/plain"
    response.write(Bytes[0xFF, 0xFE])
  when "/json"
    response.content_type = "application/json"
    response.print(%({"a": 1}))
  when "/redirect"
    response.status_code = 302
    response.headers["Location"] = "/echo"
  when "/redirect-303"
    response.status_code = 303
    response.headers["Location"] = "/method-echo"
  when "/method-echo"
    response.content_type = "text/plain"
    response.print(request.method)
  when "/slow"
    sleep 3.seconds
    response.content_type = "text/plain"
    response.print("late")
  when "/echo"
    response.content_type = "application/json"
    echoed = {} of String => String
    request.headers.each { |name, values| echoed[name.downcase] = values.join(", ") }
    response.print(echoed.to_json)
  when "/body-echo"
    response.content_type = "text/plain"
    response.print(request.body.try(&.gets_to_end) || "")
  else
    response.content_type = "text/plain"
    response.print("root")
  end
end
URI_RESULT_TEST_PORT = URI_RESULT_TEST_SERVER.bind_unused_port
spawn { URI_RESULT_TEST_SERVER.listen }
Fiber.yield

URI_RESULT_TEST_URL = "http://127.0.0.1:#{URI_RESULT_TEST_PORT.port}"

describe "uri response assembly" do
  it "reports the HTTPError leg's msg and body for a status inside status_code" do
    result = PluginSpecHelper.run("uri", {
      "url"         => "#{URI_RESULT_TEST_URL}/missing",
      "status_code" => "200,404",
    })
    result["failed"]?.must_be_nil
    result["msg"].must_equal("HTTP Error 404: Not Found")
    result["body"].must_equal("missing-body")
    # fetch_url's HTTPError leg never fills the cookie jar keys.
    result.as_h.has_key?("cookies").must_equal(false)
    result.as_h.has_key?("cookies_string").must_equal(false)
    result.as_h.has_key?("content").must_equal(false)
  end

  it "uses urllib's HTTPError text for a failure status outside status_code" do
    result = PluginSpecHelper.run("uri", {
      "url"            => "#{URI_RESULT_TEST_URL}/missing",
      "return_content" => "true",
    })
    result["failed"].must_equal(true)
    result["msg"].must_equal("Status code was 404 and not [200]: HTTP Error 404: Not Found")
    result["content"].must_equal("missing-body")
  end

  it "fills json for a +json structured suffix content type" do
    result = PluginSpecHelper.run("uri", {"url" => "#{URI_RESULT_TEST_URL}/vendor"})
    result["json"]["vendor"].must_equal(true)
  end

  it "urljoins a Location header against the request URL" do
    result = PluginSpecHelper.run("uri", {
      "url"              => "#{URI_RESULT_TEST_URL}/redirect",
      "follow_redirects" => "none",
      "status_code"      => "302",
    })
    result["msg"].must_equal("HTTP Error 302: Found")
    result["location"].must_equal("#{URI_RESULT_TEST_URL}/echo")
    result.as_h.has_key?("content_type").must_equal(false)
  end

  it "converts a key=value headers string like check_type_dict" do
    result = PluginSpecHelper.run("uri", {
      "url"     => "#{URI_RESULT_TEST_URL}/echo",
      "headers" => "X-Test=v1",
    })
    result["json"]["x-test"].must_equal("v1")
  end

  it "converts a Python-literal headers string like check_type_dict" do
    result = PluginSpecHelper.run("uri", {
      "url"     => "#{URI_RESULT_TEST_URL}/echo",
      "headers" => "{'X-From': 'pylit'}",
    })
    result["json"]["x-from"].must_equal("pylit")
  end

  it "encodes a form-urlencoded list of pairs like urlencode(doseq)" do
    result = PluginSpecHelper.run("uri", {
      "url"            => "#{URI_RESULT_TEST_URL}/body-echo",
      "method"         => "POST",
      "body_format"    => "form-urlencoded",
      "body"           => Krikri::NON_STRING_PARAM_PREFIX + %([["name", "a b"], ["other", "c"]]),
      "return_content" => "true",
    })
    result["content"].must_equal("name=a+b&other=c")
  end

  it "expands a mapping's list members and drops nulls like urlencode(doseq)" do
    result = PluginSpecHelper.run("uri", {
      "url"            => "#{URI_RESULT_TEST_URL}/body-echo",
      "method"         => "POST",
      "body_format"    => "form-urlencoded",
      "body"           => Krikri::NON_STRING_PARAM_PREFIX + %({"a": [1, 2, null], "b": null, "c": true}),
      "return_content" => "true",
    })
    result["content"].must_equal("a=1&a=2&c=True")
  end

  it "sends a string form-urlencoded body verbatim" do
    result = PluginSpecHelper.run("uri", {
      "url"            => "#{URI_RESULT_TEST_URL}/body-echo",
      "method"         => "POST",
      "body_format"    => "form-urlencoded",
      "body"           => "a=1&b=2",
      "return_content" => "true",
    })
    result["content"].must_equal("a=1&b=2")
  end

  it "keeps a HEAD a HEAD through a 303 redirect" do
    result = PluginSpecHelper.run("uri", {
      "url"              => "#{URI_RESULT_TEST_URL}/redirect-303",
      "method"           => "HEAD",
      "follow_redirects" => "all",
      "return_content"   => "true",
    })
    # urllib's redirect_request only downgrades a non-HEAD method on 303, so
    # the final request is still a HEAD and its body stays empty (a GET
    # downgrade would have returned /method-echo's "GET" as content).
    result["content"].must_equal("")
  end

  it "registers the creates: short-circuit without a msg" do
    path = PluginSpecHelper.tmp_path("uri-creates-exists")
    File.write(path, "")
    result = PluginSpecHelper.run("uri", {
      "url"     => "#{URI_RESULT_TEST_URL}/ok",
      "creates" => path,
    })
    result["stdout"].must_equal("skipped, since '#{path}' exists")
    result["stdout_lines"][0].must_equal("skipped, since '#{path}' exists")
    result.as_h.has_key?("msg").must_equal(false)
  end

  it "sanitizes no_log values in keys and values like uri.py" do
    result = PluginSpecHelper.run("uri", {
      "url"          => "#{URI_RESULT_TEST_URL}/json",
      "url_username" => "user",
      "url_password" => "a",
    })
    # sanitize_keys renames keys, remove_values rewrites the values (the
    # NO_MODIFY_KEYS exemption covers key NAMES only).
    result.as_h["st********tus"].must_equal(200)
    result.as_h.has_key?("status").must_equal(false)
    result["content_type"].must_equal("********pplic********tion/json")
    result["json"].as_h.has_key?("VALUE_SPECIFIED_IN_NO_LOG_PARAMETER").must_equal(true)
  end

  it "refuses an invalid-UTF-8 content body" do
    result = PluginSpecHelper.run("uri", {
      "url"            => "#{URI_RESULT_TEST_URL}/binary",
      "return_content" => "true",
    })
    result["failed"].must_equal(true)
    result["msg"].must_equal("Task failed: Refusing to deserialize an invalid UTF8 string value: " \
                             "'utf-8' codec can't encode characters in position 0-1: surrogates not allowed")
  end

  it "creates a new dest with 0666 & ~umask like atomic_move" do
    path = PluginSpecHelper.tmp_path("uri-dest-mode")
    PluginSpecHelper.run("uri", {
      "url"  => "#{URI_RESULT_TEST_URL}/ok",
      "dest" => path,
    }, umask: 0o022)
    File.info(path).permissions.value.to_i32.must_equal(0o644)

    File.delete(path)
    PluginSpecHelper.run("uri", {
      "url"  => "#{URI_RESULT_TEST_URL}/ok",
      "dest" => path,
    }, umask: 0o002)
    File.info(path).permissions.value.to_i32.must_equal(0o664)
  end

  it "drops a comma-joined unredirected_headers list on the redirect hop" do
    result = PluginSpecHelper.run("uri", {
      "url"                  => "#{URI_RESULT_TEST_URL}/redirect",
      "headers"              => %({"X-Secret": "s3"}),
      "unredirected_headers" => "X-Secret",
    })
    result["redirected"].must_equal(true)
    result["json"].as_h.has_key?("x-secret").must_equal(false)
  end

  it "reports a post-connect timeout as urls.py's OSError branch" do
    result = PluginSpecHelper.run("uri", {
      "url"     => "#{URI_RESULT_TEST_URL}/slow",
      "timeout" => "1",
    })
    result["failed"].must_equal(true)
    result["msg"].must_equal("Status code was -1 and not [200]: Connection failure: timed out")
  end
end
