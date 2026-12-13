require "../minitest_helper"
require "../../src/krikri/plugin_helpers/docker_login"
require "json"

# Unit-tests the docker_login helper against real community.docker
# 5.2.1's own behavior: _api/auth.py's parse_auth/load_config/
# resolve_authconfig, DockerFileStore's get/store/erase (base64
# "user:pass" entries under auths[<registry>], json.dumps(indent=4,
# sort_keys=True) rewrite) and the Python json/str conversions the
# config file exposes. Issue #2569 - the module no longer shells out to
# the docker CLI, so this file store is the whole login path.
private DLOG = Krikri::PluginHelpers::DockerLogin

private def dlog_tmp_file(name : String, content : String? = nil) : String
  path = PluginSpecHelper.tmp_path(name)
  File.write(path, content) if content
  path
end

describe Krikri::PluginHelpers::DockerLogin do
  describe ".python_json_dumps" do
    it "renders an empty object like Python's json.dumps(indent=4)" do
      DLOG.python_json_dumps(JSON.parse(%({})))
        .must_equal("{}")
    end

    it "renders nested objects with 4-space indents and sorted keys" do
      DLOG.python_json_dumps(JSON.parse(%({"z": 1, "auths": {"b": {"auth": "x"}, "a": {}}})))
        .must_equal(%({\n    "auths": {\n        "a": {},\n        "b": {\n            "auth": "x"\n        }\n    },\n    "z": 1\n}))
    end

    it "renders lists one item per line and empty lists inline" do
      DLOG.python_json_dumps(JSON.parse(%({"a": [1, true, null, "x"], "b": []})))
        .must_equal(%({\n    "a": [\n        1,\n        true,\n        null,\n        "x"\n    ],\n    "b": []\n}))
    end

    it "escapes non-ASCII and control bytes like ensure_ascii=True" do
      value = JSON.parse({"k" => "café\u0001\n\""}.to_json)
      DLOG.python_json_dumps(value)
        .must_equal(%({\n    "k": "caf\\u00e9\\u0001\\n\\""\n}))
    end

    it "escapes astral characters as surrogate pairs" do
      value = JSON.parse({"k" => "\u{1F600}"}.to_json)
      DLOG.python_json_dumps(value)
        .must_equal(%({\n    "k": "\\ud83d\\ude00"\n}))
    end
  end

  describe ".decode_auth" do
    it "decodes base64 user:pass entries" do
      username, password = DLOG.decode_auth(Base64.strict_encode("docker:rekcod"))
      username.must_equal("docker")
      password.must_equal("rekcod")
    end

    it "supports colons inside passwords" do
      username, password = DLOG.decode_auth(Base64.strict_encode("docker:pa:ss:word"))
      username.must_equal("docker")
      password.must_equal("pa:ss:word")
    end

    it "raises Python's unpack error when the decoded entry has no colon" do
      error = assert_raises(Krikri::PluginHelpers::DockerLogin::AuthDecodeError) { DLOG.decode_auth(Base64.strict_encode("no-colon")) }
      error.message.must_equal("not enough values to unpack (expected 2, got 1)")
    end

    it "discards non-alphabet characters like b64decode(validate=False)" do
      # "!!!!" decodes to the empty string, so real fails the unpack.
      error = assert_raises(Krikri::PluginHelpers::DockerLogin::AuthDecodeError) { DLOG.decode_auth("!!!!") }
      error.message.must_equal("not enough values to unpack (expected 2, got 1)")
    end
  end

  describe ".resolve_index_name" do
    it "strips schemes/paths and folds the legacy index host onto docker.io" do
      DLOG.resolve_index_name("https://index.docker.io/v1/").must_equal("docker.io")
      DLOG.resolve_index_name("https://index.docker.io").must_equal("docker.io")
      DLOG.resolve_index_name("index.docker.io").must_equal("docker.io")
      DLOG.resolve_index_name("https://ghcr.io").must_equal("ghcr.io")
      DLOG.resolve_index_name("ghcr.io/team").must_equal("ghcr.io")
    end
  end

  describe ".parse_auth" do
    it "decodes the lower-case view with an email slot" do
      auth = Base64.strict_encode("docker:rekcod")
      parsed = DLOG.parse_auth(JSON.parse(%({"reg": {"auth": "#{auth}", "email": "a@b.c"}})))
      entry = parsed["reg"]
      entry.keys.must_equal(["username", "password", "email", "serveraddress"])
      entry["username"].as_s.must_equal("docker")
      entry["password"].as_s.must_equal("rekcod")
      entry["email"].as_s.must_equal("a@b.c")
      entry["serveraddress"].as_s.must_equal("reg")
    end

    it "keeps a None email slot for an entry without one" do
      auth = Base64.strict_encode("docker:rekcod")
      parsed = DLOG.parse_auth(JSON.parse(%({"reg": {"auth": "#{auth}"}})))
      parsed["reg"]["email"].raw.must_be_nil
    end

    it "maps an identitytoken entry" do
      parsed = DLOG.parse_auth(JSON.parse(%({"reg": {"identitytoken": "tok"}})))
      parsed["reg"].keys.must_equal(["IdentityToken"])
    end

    it "keeps an empty entry when auth is absent (helper-managed)" do
      parsed = DLOG.parse_auth(JSON.parse(%({"reg": {}})))
      parsed["reg"].must_be_empty
    end

    it "raises InvalidConfigFile for a non-dict entry" do
      error = assert_raises(Krikri::PluginHelpers::DockerLogin::InvalidConfigFile) do
        DLOG.parse_auth(JSON.parse(%({"reg": "nope"})))
      end
      error.message.must_equal("Invalid configuration for registry reg")
    end

    it "returns an empty view for a non-dict entry when errors are tolerated" do
      DLOG.parse_auth(JSON.parse(%({"reg": "nope"})), raise_on_error: false).must_be_empty
    end
  end

  describe ".load_config" do
    it "returns an empty config for a missing file" do
      DLOG.load_config(dlog_tmp_file("missing.json"), home: "/nonexistent-krikri-home").empty?.must_equal(true)
    end

    it "falls back to the legacy key = value format" do
      auth = Base64.strict_encode("legacy:pass")
      path = dlog_tmp_file("legacy.cfg", "auth = #{auth}\nemail = old@example.com\n")
      config = DLOG.load_config(path)
      entry = config.auths["docker.io"]
      entry["username"].as_s.must_equal("legacy")
      entry["password"].as_s.must_equal("pass")
      entry["email"].as_s.must_equal("old@example.com")
      entry["serveraddress"].as_s.must_equal(Krikri::PluginHelpers::DockerLogin::INDEX_URL)
    end
  end

  describe "AuthConfig#resolve_authconfig" do
    it "matches an exact key" do
      config = Krikri::PluginHelpers::DockerLogin::AuthConfig.new(auths: {"ghcr.io" => {"username" => JSON::Any.new("u")}})
      config.resolve_authconfig("ghcr.io").not_nil!["username"].as_s.must_equal("u")
    end

    it "matches a scheme-prefixed key for the same host" do
      config = Krikri::PluginHelpers::DockerLogin::AuthConfig.new(auths: {"https://ghcr.io" => {"username" => JSON::Any.new("u")}})
      config.resolve_authconfig("ghcr.io").not_nil!["username"].as_s.must_equal("u")
    end

    it "folds the hub's legacy URL onto docker.io" do
      config = Krikri::PluginHelpers::DockerLogin::AuthConfig.new(auths: {Krikri::PluginHelpers::DockerLogin::INDEX_URL => {"username" => JSON::Any.new("u")}})
      config.resolve_authconfig("docker.io").not_nil!["username"].as_s.must_equal("u")
      config.resolve_authconfig(Krikri::PluginHelpers::DockerLogin::INDEX_URL).not_nil!["username"].as_s.must_equal("u")
    end

    it "returns nil when nothing matches" do
      config = Krikri::PluginHelpers::DockerLogin::AuthConfig.new(auths: {"ghcr.io" => {"username" => JSON::Any.new("u")}})
      config.resolve_authconfig("quay.io").must_be_nil
    end
  end

  describe "DockerFileStore" do
    it "reads a stored entry and raises CredentialsNotFound otherwise" do
      auth = Base64.strict_encode("docker:rekcod")
      path = dlog_tmp_file("read.json", %({"auths": {"reg": {"auth": "#{auth}"}}}))
      store = Krikri::PluginHelpers::DockerLogin::DockerFileStore.new(path)
      credentials = store.get("reg")
      credentials.username.must_equal("docker")
      credentials.secret.must_equal("rekcod")
      assert_raises(Krikri::PluginHelpers::DockerLogin::CredentialsNotFound) { store.get("other") }
    end

    it "raises CredentialsNotFound for a null server (Python's get(None))" do
      path = dlog_tmp_file("null-server.json", %({"auths": {}}))
      store = Krikri::PluginHelpers::DockerLogin::DockerFileStore.new(path)
      assert_raises(Krikri::PluginHelpers::DockerLogin::CredentialsNotFound) { store.get(nil) }
    end

    it "writes the pretty, sorted config with mode 0600 on creation" do
      path = dlog_tmp_file("fresh.json")
      File.delete?(path)
      Krikri::PluginHelpers::DockerLogin::DockerFileStore.new(path).store("registry.example.com", "alice", "sekret")
      File.read(path).must_equal(%({\n    "auths": {\n        "registry.example.com": {\n            "auth": "YWxpY2U6c2VrcmV0"\n        }\n    }\n}))
      File.info(path).permissions.value.must_equal(0o600)
    end

    it "preserves an existing config's mode and other keys" do
      path = dlog_tmp_file("existing.json", %({"auths": {"keep": {"auth": "eA=="}}, "experimental": "disabled"}))
      File.chmod(path, 0o644)
      store = Krikri::PluginHelpers::DockerLogin::DockerFileStore.new(path)
      store.store("registry.example.com", "alice", "sekret")
      File.info(path).permissions.value.must_equal(0o644)
      File.read(path).must_equal(%({\n    "auths": {\n        "keep": {\n            "auth": "eA=="\n        },\n        "registry.example.com": {\n            "auth": "YWxpY2U6c2VrcmV0"\n        }\n    },\n    "experimental": "disabled"\n}))
    end

    it "erases only the requested entry and leaves a missing one untouched" do
      path = dlog_tmp_file("erase.json", %({"auths": {"a": {"auth": "eA=="}, "b": {"auth": "eQ=="}}}))
      store = Krikri::PluginHelpers::DockerLogin::DockerFileStore.new(path)
      store.erase("a").must_equal(true)
      JSON.parse(File.read(path))["auths"].as_h.keys.must_equal(["b"])
      store.erase("a").must_equal(false)
      JSON.parse(File.read(path))["auths"].as_h.keys.must_equal(["b"])
    end

    it "raises Python's empty-dirname crash for a bare relative path" do
      store = Krikri::PluginHelpers::DockerLogin::DockerFileStore.new("relative-config.json")
      error = assert_raises(Krikri::PluginHelpers::DockerLogin::StoreError) { store.store("reg", "u", "p") }
      error.message.must_equal("[Errno 2] No such file or directory: ''")
    end
  end

  describe "CredentialStore" do
    it "reports a helper that is not on PATH like the SDK" do
      error = assert_raises(Krikri::PluginHelpers::DockerLogin::InitializationError) { Krikri::PluginHelpers::DockerLogin::CredentialStore.new("krikri-no-such-helper") }
      error.message.must_equal("docker-credential-krikri-no-such-helper not installed or not available in PATH")
    end
  end
end
