require "../minitest_helper"
require "../../src/krikri/plugin_helpers/docker_image_build_args"

# Pure conversions behind community.docker.docker_image_build, pinned against
# ansible-core 2.21.6's formatters.human_to_bytes / compat.LooseVersion and
# community.docker 5.2.1's docker_image_build.py (issue #2597). Every expected
# string below was captured from real ansible-playbook driving that module
# with a stub `docker` CLI, so the wording is real's, not krikri's.
private H = Krikri::PluginHelpers::DockerImageBuildArgs

private def dib_outputs(json : String) : Array(Hash(String, JSON::Any))
  JSON.parse(json).as_a.map(&.as_h)
end

private def dib_params(extra : Hash(String, String) = {} of String => String) : Hash(String, String)
  {"name" => "example/img", "path" => "/ctx", "tag" => "latest"}.merge(extra)
end

describe Krikri::PluginHelpers::DockerImageBuildArgs do
  describe ".human_to_bytes" do
    it "treats a bare number as bytes" do
      H.human_to_bytes("64").must_equal({64_i128, nil})
    end

    it "applies the binary size ranges" do
      H.human_to_bytes("128M").must_equal({134217728_i128, nil})
      H.human_to_bytes("1K").must_equal({1024_i128, nil})
      H.human_to_bytes("12M ").must_equal({12582912_i128, nil})
    end

    it "accepts the long unit spellings case-insensitively" do
      H.human_to_bytes("12 byte").must_equal({12_i128, nil})
      H.human_to_bytes("12Megabyte").must_equal({12582912_i128, nil})
    end

    it "rounds halves to even like Python's round()" do
      H.human_to_bytes("0.5").must_equal({0_i128, nil})
      H.human_to_bytes("1.5").must_equal({2_i128, nil})
      H.human_to_bytes("2.5").must_equal({2_i128, nil})
    end

    it "rejects an unknown suffix with the full size list" do
      H.human_to_bytes("12X").must_equal({nil, "human_to_bytes() failed to convert 12X (unit = X). The suffix must be one of Y, Z, E, P, T, G, M, K, B"})
    end

    it "names both byte spellings for the B range" do
      H.human_to_bytes("12 bytes").must_equal({nil, "human_to_bytes() failed to convert 12 bytes. Value is not a valid string (expect B or byte)"})
      H.human_to_bytes("12Mb").must_equal({nil, "human_to_bytes() failed to convert 12Mb. Value is not a valid string (expect MB or M)"})
    end

    it "cannot interpret a leading space, a sign or prose" do
      H.human_to_bytes(" 12M").must_equal({nil, "human_to_bytes() can't interpret following string:  12M"})
      H.human_to_bytes("-1M").must_equal({nil, "human_to_bytes() can't interpret following string: -1M"})
      H.human_to_bytes("abc").must_equal({nil, "human_to_bytes() can't interpret following string: abc"})
    end
  end

  describe ".quote_csv" do
    it "leaves a plain subarg alone" do
      H.quote_csv("type=local").must_equal("type=local")
      H.quote_csv("dest=/tmp/out").must_equal("dest=/tmp/out")
    end

    it "quotes a comma-joined name list and doubles inner quotes" do
      H.quote_csv("name=a:v1,b:v2").must_equal(%("name=a:v1,b:v2"))
      H.quote_csv(%(name=a"b)).must_equal(%("name=a""b"))
    end

    it "quotes leading or trailing whitespace" do
      H.quote_csv("dest=/tmp/a ").must_equal(%("dest=/tmp/a "))
    end
  end

  describe ".parse_repository_tag" do
    it "returns no tag for a bare name" do
      H.parse_repository_tag("example/img").must_equal({"example/img", nil})
    end

    it "splits a trailing tag" do
      H.parse_repository_tag("localhost:5000/example/img").must_equal({"localhost:5000/example/img", nil})
      H.parse_repository_tag("example/img:v1").must_equal({"example/img", "v1"})
    end

    it "prefers the digest sign over the last colon" do
      H.parse_repository_tag("example/img@sha256:abc").must_equal({"example/img", "sha256:abc"})
    end
  end

  describe ".valid_tag? / .image_name_id?" do
    it "accepts docker's tag alphabet and rejects anything else" do
      H.valid_tag?("1.2.3_x-y").must_equal(true)
      H.valid_tag?("").must_equal(false)
      H.valid_tag?("", allow_empty: true).must_equal(true)
      H.valid_tag?("bad tag").must_equal(false)
      H.valid_tag?("v" * 129).must_equal(false)
    end

    it "only treats a sha256 digest as an id" do
      id = "sha256:" + "a" * 64
      H.image_name_id?(id).must_equal(true)
      H.image_name_id?("sha256:" + "a" * 63).must_equal(false)
      H.image_name_id?("example/img").must_equal(false)
    end
  end

  describe ".loose_version_compare" do
    it "orders dotted versions numerically" do
      H.loose_version_compare("0.5.0", "0.6.0").must_equal({true, nil})
      H.loose_version_compare("0.6.0", "0.6.0").must_equal({false, nil})
      H.loose_version_compare("0.10.2", "0.6.0").must_equal({false, nil})
    end

    it "compares a prefix as shorter, like Python lists" do
      # real fails the multi-output gate on "0.13" for exactly this reason
      H.loose_version_compare("0.13", "0.13.0").must_equal({true, nil})
    end

    it "keeps letter components as strings, so a release candidate does not crash" do
      # 0.6.0rc1 -> [0, 6, 0, "rc", 1], which is greater than [0, 6, 0]
      H.loose_version_compare("0.6.0rc1", "0.6.0").must_equal({false, nil})
    end

    it "reports the TypeError a str/int component pair raises in real" do
      H.loose_version_compare("0.6.alpha", "0.6.0").must_equal({false, "'<' not supported between instances of 'str' and 'int'"})
    end

    it "reports the AttributeError an empty version raises in real" do
      H.loose_version_compare("", "0.6.0").must_equal({false, "'LooseVersion' object has no attribute 'version'"})
    end
  end

  describe ".normalize_outputs" do
    it "passes an empty output list through" do
      normalized = H.normalize_outputs(dib_outputs("[]"), "example/img:latest", "0.23.0")
      normalized[:outputs].must_equal([] of Hash(String, JSON::Any))
      normalized[:error].must_be_nil
      normalized[:crash].must_be_nil
    end

    it "appends an image output for name:tag when none carries it" do
      normalized = H.normalize_outputs(dib_outputs(%([{"type": "local", "dest": "/tmp/out"}])), "example/img:latest", "0.23.0")
      normalized[:outputs].size.must_equal(2)
      appended = normalized[:outputs][1]
      appended["type"].as_s.must_equal("image")
      appended["name"].as_a.map(&.as_s).must_equal(["example/img:latest"])
      appended["push"].as_bool.must_equal(false)
    end

    it "names an image output that has no name instead of appending" do
      normalized = H.normalize_outputs(dib_outputs(%([{"type": "image"}])), "example/img:latest", "0.23.0")
      normalized[:outputs].size.must_equal(1)
      normalized[:outputs][0]["name"].as_a.map(&.as_s).must_equal(["example/img:latest"])
    end

    it "appends when the image output names something else" do
      normalized = H.normalize_outputs(dib_outputs(%([{"type": "image", "name": ["other/img:v1"], "push": true}])), "example/img:latest", "0.23.0")
      normalized[:outputs].size.must_equal(2)
    end

    it "treats a plain string name as a comma-split list" do
      normalized = H.normalize_outputs(dib_outputs(%([{"type": "image", "name": "example/img:latest,other/img:v2"}])), "example/img:latest", "0.23.0")
      normalized[:outputs].size.must_equal(1)
    end

    it "fails the append on a buildx older than 0.13.0" do
      normalized = H.normalize_outputs(dib_outputs(%([{"type": "local", "dest": "/tmp/out"}])), "example/img:latest", "0.12.0")
      normalized[:error].must_equal("The output does not include an image with name example/img:latest, and the Docker buildx plugin has version 0.12.0 which only supports one output.")
    end

    it "propagates the LooseVersion crash from the append's gate" do
      normalized = H.normalize_outputs(dib_outputs(%([{"type": "local", "dest": "/tmp/out"}])), "example/img:latest", "0.13.alpha")
      normalized[:crash].must_equal("'<' not supported between instances of 'str' and 'int'")
    end
  end

  describe ".argv" do
    it "builds the plain --tag form when there are no outputs" do
      args, environ = H.argv(dib_params, "example/img", "latest", "/ctx", nil, dib_outputs("[]"))
      args.must_equal(["buildx", "build", "--progress", "plain", "--tag", "example/img:latest", "--", "/ctx"])
      environ.must_be_empty
    end

    it "orders every flag the way real's add_args does" do
      params = dib_params({
        "dockerfile" => "Dockerfile",
        "cache_from" => %(["cache/a:v1"]),
        "pull"       => "true",
        "network"    => "host",
        "nocache"    => "true",
        "etc_hosts"  => %({"host-b": "10.0.0.2", "host-a": "10.0.0.1"}),
        "args"       => %({"ZED": "5", "ALPHA": true, "EMPTY": null}),
        "target"     => "builder",
        "platform"   => %(["linux/amd64", "linux/arm64"]),
        "labels"     => %({"b": "two", "a": "one"}),
      })
      args, _environ = H.argv(params, "example/img", "1.2", "/ctx", 134217728_i128, dib_outputs("[]"))
      args.must_equal([
        "buildx", "build", "--progress", "plain", "--tag", "example/img:1.2",
        "--file", "/ctx/Dockerfile", "--cache-from", "cache/a:v1", "--pull",
        "--network", "host", "--no-cache",
        "--add-host", "host-a:10.0.0.1", "--add-host", "host-b:10.0.0.2",
        "--build-arg", "ALPHA=true", "--build-arg", "EMPTY=None", "--build-arg", "ZED=5",
        "--target", "builder", "--platform", "linux/amd64", "--platform", "linux/arm64",
        "--shm-size", "134217728",
        "--label", "a=one", "--label", "b=two",
        "--", "/ctx",
      ])
    end

    it "omits --shm-size for a zero byte value" do
      args, _environ = H.argv(dib_params, "example/img", "latest", "/ctx", 0_i128, dib_outputs("[]"))
      args.must_equal(["buildx", "build", "--progress", "plain", "--tag", "example/img:latest", "--", "/ctx"])
    end

    it "drops --tag as soon as an output is present and renders the fix-up entry" do
      outputs = dib_outputs(%([{"type": "local", "dest": "/tmp/out"}]))
      normalized = H.normalize_outputs(outputs, "example/img:latest", "0.23.0")
      args, _environ = H.argv(dib_params, "example/img", "latest", "/ctx", nil, normalized[:outputs])
      args.must_equal([
        "buildx", "build", "--progress", "plain",
        "--output", "type=local,dest=/tmp/out",
        "--output", "type=image,name=example/img:latest",
        "--", "/ctx",
      ])
    end

    it "csv-quotes a multi-name image output" do
      outputs = dib_outputs(%([{"type": "image", "name": "a:v1,b:v2", "push": "no"}]))
      args, _environ = H.argv(dib_params, "example/img", "latest", "/ctx", nil, outputs)
      args.must_equal([
        "buildx", "build", "--progress", "plain",
        "--output", %(type=image,"name=a:v1,b:v2"),
        "--", "/ctx",
      ])
    end

    it "renders push=true only for a true value" do
      outputs = dib_outputs(%([{"type": "image", "name": ["example/img:latest"], "push": true}]))
      args, _environ = H.argv(dib_params, "example/img", "latest", "/ctx", nil, outputs)
      args.must_equal(["buildx", "build", "--progress", "plain", "--output", "type=image,name=example/img:latest,push=true", "--", "/ctx"])
    end

    it "renders docker/tar export destinations" do
      outputs = dib_outputs(%([{"type": "docker", "dest": "/tmp/img.tar"}, {"type": "tar", "dest": "/tmp/out.tar"}]))
      args, _environ = H.argv(dib_params, "example/img", "latest", "/ctx", nil, outputs)
      args.must_equal([
        "buildx", "build", "--progress", "plain",
        "--output", "type=docker,dest=/tmp/img.tar",
        "--output", "type=tar,dest=/tmp/out.tar",
        "--", "/ctx",
      ])
    end

    it "reproduces real's env-secret bug: env=None for type=env" do
      params = dib_params({"secrets" => %([{"id": "e1", "type": "env", "env": "MY_SECRET"}])})
      args, environ = H.argv(params, "example/img", "latest", "/ctx", nil, dib_outputs("[]"))
      args.must_equal(["buildx", "build", "--progress", "plain", "--tag", "example/img:latest", "--secret", "id=e1,type=env,env=None", "--", "/ctx"])
      environ.must_be_empty
    end

    it "renders a file secret with its src" do
      params = dib_params({"secrets" => %([{"id": "f1", "type": "file", "src": "/tmp/secret"}])})
      args, _environ = H.argv(params, "example/img", "latest", "/ctx", nil, dib_outputs("[]"))
      args.must_include("id=f1,type=file,src=/tmp/secret")
    end

    it "passes a type=value secret through a random environment variable" do
      params = dib_params({"secrets" => %([{"id": "v1", "type": "value", "value": "hunter2"}, {"id": "v2", "type": "value", "value": "second"}])})
      args, environ = H.argv(params, "example/img", "latest", "/ctx", nil, dib_outputs("[]"))
      names = environ.keys
      names.size.must_equal(2)
      names[0].matches?(%r{\AANSIBLE_DOCKER_COMPOSE_ENV_SECRET_[A-Za-z0-9+/]{22}_0\z}).must_equal(true)
      names[1].matches?(%r{\AANSIBLE_DOCKER_COMPOSE_ENV_SECRET_[A-Za-z0-9+/]{22}_1\z}).must_equal(true)
      # ONE prefix per invocation, like real's lazy random_prefix
      names[0].split('_')[5].must_equal(names[1].split('_')[5])
      environ[names[0]].must_equal("hunter2")
      args.must_include("id=v1,type=env,env=#{names[0]}")
      args.must_include("id=v2,type=env,env=#{names[1]}")
    end

    it "accepts a k=v string for a dict param (check_type_dict's second form)" do
      params = dib_params({"args" => "ZED=5,ALPHA=true"})
      args, _environ = H.argv(params, "example/img", "latest", "/ctx", nil, dib_outputs("[]"))
      args.must_equal([
        "buildx", "build", "--progress", "plain", "--tag", "example/img:latest",
        "--build-arg", "ALPHA=true", "--build-arg", "ZED=5", "--", "/ctx",
      ])
    end
  end
end
