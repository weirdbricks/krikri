require "compress/gzip"
require "compress/zip"
require "crystar"
require "digest/crc32"
require "file_utils"
require "http/server"
require "openssl"
require "zip64"
require "../minitest_helper"
require "../../src/krikri/module_registry"
require "../../src/krikri/param_sentinels"

# The param wire is strings-only: a non-string YAML scalar literal reaches
# a plugin carrying the parser's own marker (json_file_test's pattern),
# which is how an explicit null param is reproduced here.
private def marked(json : String) : String
  Krikri::NON_STRING_PARAM_PREFIX + json
end

# github_release_install - krikri's own GitHub-release binary installer
# (issue #3790). It has no ansible-playbook counterpart to diff against
# (no core/community module installs a release asset), so these are plain
# regression specs against a local HTTP::Server stubbing the GitHub API
# shape + assets, reached through the module's internal `_api_base` seam
# (the apt_repository `_ppa_api_base` pattern - NOT a target env var,
# which could redirect token-bearing requests).
#
# The stub state is shared and mutable, so the describe is serial!.

# Mutable stub state: every request is recorded (path + Authorization
# header) so the fast-path zero-HTTP and redirect-stripping specs can
# count/inspect them.
private class GithubStub
  property requests : Array(String) = [] of String
  property auths : Array(String?) = [] of String?
  property latest_release : JSON::Any? = nil
  property? latest_forbidden : Bool = false
  property tag_releases : Hash(String, JSON::Any | Int32) = {} of String => JSON::Any | Int32
  property releases_page : Array(JSON::Any) = [] of JSON::Any
  property asset_bytes : Hash(String, Bytes) = {} of String => Bytes
  property sidecars : Hash(String, String) = {} of String => String

  def reset
    requests.clear
    auths.clear
    self.latest_release = nil
    self.latest_forbidden = false
    tag_releases.clear
    releases_page.clear
    asset_bytes.clear
    sidecars.clear
  end

  def count
    requests.size
  end
end

private STUB = GithubStub.new

private GRI_SERVER = HTTP::Server.new do |context|
  request = context.request
  response = context.response
  STUB.requests << "#{request.method} #{request.path}"
  STUB.auths << request.headers["Authorization"]?

  path = request.path
  case
  when path == "/repos/acme/tool/releases/latest"
    if STUB.latest_forbidden?
      response.status_code = 403
      response.headers["X-Ratelimit-Remaining"] = "0"
      response.headers["Retry-After"] = "30"
      response.print(%({"message": "API rate limit exceeded for this IP", "status": "403"}))
    elsif release = STUB.latest_release
      response.status_code = 200
      response.print(release.to_json)
    else
      response.status_code = 404
      response.print(%({"message": "Not Found", "status": "404"}))
    end
  when path.starts_with?("/repos/") && path.includes?("/releases/tags/")
    key = path.lchop("/repos/").gsub("/releases/tags/", "@")
    case answer = STUB.tag_releases[key]?
    when JSON::Any
      response.status_code = 200
      response.print(answer.to_json)
    else
      response.status_code = 404
      response.print(%({"message": "Not Found", "status": "404"}))
    end
  when path == "/repos/acme/tool/releases" && request.query == "per_page=100"
    response.status_code = 200
    response.print(STUB.releases_page.to_json)
  when path.starts_with?("/assets/")
    name = path["/assets/".size..]
    if bytes = STUB.asset_bytes[name]?
      response.status_code = 200
      response.headers["Content-Length"] = bytes.size.to_s
      # IO#print(Bytes) would write the inspect STRING, not the bytes.
      response.print(String.new(bytes))
    else
      response.status_code = 404
    end
  when path.starts_with?("/redirect/")
    name = path["/redirect/".size..]
    response.status_code = 302
    response.headers["Location"] = "/assets/#{name}"
  when path.starts_with?("/sidecar/")
    name = path["/sidecar/".size..]
    if text = STUB.sidecars[name]?
      response.status_code = 200
      response.print(text)
    else
      response.status_code = 404
    end
  else
    response.status_code = 404
  end
end
GRI_ADDRESS = GRI_SERVER.bind_unused_port
spawn { GRI_SERVER.listen }
Fiber.yield

private GRI_BASE = "http://#{GRI_ADDRESS}"

# A GitHub release JSON in the shape the plugin reads: tag_name, draft,
# prerelease and assets[].name/browser_download_url (pointing back at
# the stub's /assets/ routes).
private def release_json(tag : String, assets : Array(String),
                         draft : Bool = false, prerelease : Bool = false) : JSON::Any
  payload = {
    "tag_name"   => tag,
    "draft"      => draft,
    "prerelease" => prerelease,
    "assets"     => assets.map do |name|
      {"name" => name, "browser_download_url" => "#{GRI_BASE}/assets/#{name}"}
    end,
  }
  JSON.parse(payload.to_json)
end

# The standard param set for the stub repo, minus whatever a test adds.
private def base_params(symlink : String, install_dir : String, tag : String? = nil) : Hash(String, String)
  params = {
    "repo"        => "acme/tool",
    "symlink"     => symlink,
    "asset"       => "tool_*_linux_amd64.tar.gz",
    "install_dir" => install_dir,
    "_api_base"   => GRI_BASE,
  }
  params["tag"] = tag if tag
  params
end

# ---- fixtures (all Crystal-side, same composition the extraction
# helper's unit specs use: crystar's writer for the tar family, stdlib
# gzip for the compressed tar, Zip64::Writer for the DEFLATED zip,
# stdlib Compress::Zip::Writer for the STORED zip - Zip64's own writer
# pairs STORED with a data descriptor its reader cannot see) ----

private GH_BIN_CONTENT = "#!/bin/sh\necho gh version 2.40.0\n"

private def tar_header(name : String, content : String = "", flag : Char = '0',
                       link_name : String = "", mode : Int64 = 0o644_i64) : Crystar::Header
  Crystar::Header.new(
    name: name,
    flag: flag.ord.to_u8,
    size: content.bytesize.to_i64,
    mode: mode,
    link_name: link_name,
  )
end

private def tar_add_file(tar : Crystar::Writer, name : String, content : String, mode : Int64 = 0o644_i64) : Nil
  tar.write_header(tar_header(name, content, mode: mode))
  tar.write(content.to_slice)
end

private def build_tar(path : String, & : Crystar::Writer ->) : Nil
  Dir.mkdir_p(File.dirname(path))
  File.open(path, "w") do |file|
    Crystar::Writer.open(file, sync_close: false) { |tar| yield tar }
  end
end

private def gzip_file(source : String, dest : String) : Nil
  Dir.mkdir_p(File.dirname(dest))
  File.open(dest, "w") do |file|
    Compress::Gzip::Writer.open(file, sync_close: false) do |gzip_stream|
      File.open(source) { |input| IO.copy(input, gzip_stream) }
    end
  end
end

# The gh CLI release shape: tar.gz with a nested bin/ member plus a
# README that must be ignored by the install.
private def gh_targz(scope : String) : Bytes
  tar_path = PluginSpecHelper.tmp_path(scope, "gh.tar")
  build_tar(tar_path) do |tar|
    tar_add_file(tar, "gh_2.40.0_linux_amd64/README.md", "readme\n")
    tar_add_file(tar, "gh_2.40.0_linux_amd64/bin/gh", GH_BIN_CONTENT, mode: 0o755_i64)
  end
  gz_path = PluginSpecHelper.tmp_path(scope, "gh.tar.gz")
  gzip_file(tar_path, gz_path)
  File.read(gz_path).to_slice
end

private def gh_zip(scope : String) : Bytes
  zip_path = PluginSpecHelper.tmp_path(scope, "gh.zip")
  Dir.mkdir_p(File.dirname(zip_path))
  File.open(zip_path, "w") do |file|
    Zip64::Writer.open(file, sync_close: false) do |zip|
      zip.add("gh_2.40.0_linux_amd64/README.md") { |io| io << "readme\n" }
      zip.add("gh_2.40.0_linux_amd64/bin/gh") { |io| io << GH_BIN_CONTENT }
    end
  end
  File.read(zip_path).to_slice
end

private def stored_zip(scope : String) : Bytes
  zip_path = PluginSpecHelper.tmp_path(scope, "stored.zip")
  data = GH_BIN_CONTENT
  Dir.mkdir_p(File.dirname(zip_path))
  File.open(zip_path, "w") do |file|
    Compress::Zip::Writer.open(file, sync_close: false) do |zip|
      entry = Compress::Zip::Writer::Entry.new("tool-1.0/bin/tool")
      entry.compression_method = Compress::Zip::CompressionMethod::STORED
      entry.crc32 = Digest::CRC32.checksum(data)
      entry.uncompressed_size = data.bytesize.to_u32
      entry.compressed_size = data.bytesize.to_u32
      zip.add(entry) { |io| io << data }
    end
  end
  File.read(zip_path).to_slice
end

# Raw (non-archive) asset bytes: an ELF-header-shaped blob that fails
# both content probes, so the module must install it as a raw binary.
private RAW_BYTES = begin
  bytes = Bytes.new(64)
  Random.new(42).random_bytes(bytes)
  bytes[0] = 0x7f_u8
  bytes[1] = 0x45_u8 # 'E'
  bytes[2] = 0x4c_u8 # 'L'
  bytes[3] = 0x46_u8 # 'F'
  bytes
end

private def sha256_hex(data : String | Bytes) : String
  digest = OpenSSL::Digest.new("SHA256")
  digest.update(data)
  digest.final.hexstring
end

# A tar containing one hostile member (used by the security specs):
# name is the member path exactly as stored ('../evil', '/abs/evil',
# or a symlink entry via flag '2').
private def hostile_tar(scope : String, name : String, flag : Char = '0', link : String = "") : Bytes
  tar_path = PluginSpecHelper.tmp_path(scope, "hostile.tar")
  build_tar(tar_path) do |tar|
    if flag == '2'
      # Symlink entries carry no data (size 0); crystar rejects a body.
      tar.write_header(tar_header(name, "", flag: flag, link_name: link, mode: 0o777_i64))
    else
      tar.write_header(tar_header(name, "evil\n", flag: flag, link_name: link))
      tar.write("evil\n".to_slice)
    end
  end
  File.read(tar_path).to_slice
end

# Per-test symlink/install_dir pair under the test's scratch subtree.
private def gri_scope(scope : String) : {String, String}
  {
    PluginSpecHelper.tmp_path(scope, "bin", "gh"),
    PluginSpecHelper.tmp_path(scope, "opt"),
  }
end

describe "github_release_install plugin" do
  serial!

  before_each do
    STUB.reset
  end

  # ---- param validation (all pre-network) ----

  it "rejects unknown parameters like a real module" do
    symlink, install_dir = gri_scope("unknown-param")
    params = base_params(symlink, install_dir, "v2.40.0")
    params["bogus"] = "x"

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Unsupported parameters")
    result["msg"].as_s.must_include("bogus")
  end

  it "requires repo, symlink and asset in that order" do
    result = PluginSpecHelper.run("github_release_install", {} of String => String)
    result["msg"].as_s.must_equal("missing required parameter: repo")

    result = PluginSpecHelper.run("github_release_install", {"repo" => "acme/tool"})
    result["msg"].as_s.must_equal("missing required parameter: symlink")

    symlink, _ = gri_scope("missing-asset")
    result = PluginSpecHelper.run("github_release_install",
      {"repo" => "acme/tool", "symlink" => symlink})
    result["msg"].as_s.must_equal("missing required parameter: asset")
  end

  it "rejects a repo that is not owner/name" do
    symlink, install_dir = gri_scope("bad-repo")
    params = base_params(symlink, install_dir, "v2.40.0")
    params["repo"] = "acme-tool"

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("repo must be owner/name")

    params["repo"] = "acme/tool?x"
    result = PluginSpecHelper.run("github_release_install", params)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("repo must be owner/name")
  end

  it "rejects a relative symlink or install_dir" do
    _, install_dir = gri_scope("relative-symlink")
    result = PluginSpecHelper.run("github_release_install",
      {"repo" => "acme/tool", "symlink" => "bin/gh", "asset" => "*", "install_dir" => install_dir, "_api_base" => GRI_BASE})
    result["msg"].as_s.must_include("symlink must be an absolute path")

    symlink, _ = gri_scope("relative-install-dir")
    result = PluginSpecHelper.run("github_release_install",
      {"repo" => "acme/tool", "symlink" => symlink, "asset" => "*", "install_dir" => "opt/gh", "_api_base" => GRI_BASE})
    result["msg"].as_s.must_include("install_dir must be an absolute path")
  end

  it "rejects a non-positive or non-integer timeout" do
    symlink, install_dir = gri_scope("bad-timeout")
    params = base_params(symlink, install_dir, "v2.40.0")
    params["timeout"] = "0"
    result = PluginSpecHelper.run("github_release_install", params)
    result["msg"].as_s.must_include("timeout must be a positive integer")

    params["timeout"] = "soon"
    result = PluginSpecHelper.run("github_release_install", params)
    result["msg"].as_s.must_include("timeout must be a positive integer")
  end

  it "rejects an invalid state" do
    symlink, install_dir = gri_scope("bad-state")
    params = base_params(symlink, install_dir, "v2.40.0")
    params["state"] = "sideways"

    result = PluginSpecHelper.run("github_release_install", params)

    result["msg"].as_s.must_equal("invalid state: sideways (expected present or absent)")
  end

  it "rejects a tag that is not a single path segment" do
    symlink, install_dir = gri_scope("bad-tag")
    params = base_params(symlink, install_dir)
    params["tag"] = "v1/evil"

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("single path segments")
  end

  it "rejects a binary member path of . or .." do
    symlink, install_dir = gri_scope("bad-binary")
    params = base_params(symlink, install_dir, "v2.40.0")
    params["binary"] = ".."

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("invalid binary member path")
  end

  # ---- release resolution + asset selection ----

  it "fails naming repo and tag when the release is missing" do
    symlink, install_dir = gri_scope("release-404")
    params = base_params(symlink, install_dir, "v2.40.0")

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("acme/tool")
    result["msg"].as_s.must_include("v2.40.0")
    result["msg"].as_s.must_include("HTTP 404")
  end

  it "surfaces rate-limit fields on 403" do
    symlink, install_dir = gri_scope("rate-limit")
    params = base_params(symlink, install_dir)
    params.delete("tag")
    STUB.latest_forbidden = true

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("rate-limit remaining: 0")
    result["msg"].as_s.must_include("retry after: 30")
    result["msg"].as_s.must_include("API rate limit exceeded")
  end

  it "retries the opposite v-spelling on 404 and installs the canonical tag" do
    symlink, install_dir = gri_scope("v-retry")
    params = base_params(symlink, install_dir, "2.40.0")
    STUB.tag_releases["acme/tool@2.40.0"] = 404
    STUB.tag_releases["acme/tool@v2.40.0"] = release_json("v2.40.0", ["tool_2.40.0_linux_amd64.tar.gz"])
    STUB.asset_bytes["tool_2.40.0_linux_amd64.tar.gz"] = gh_targz("v-retry")

    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(true)
    result["tag"].as_s.must_equal("v2.40.0")
    File.symlink?(symlink).must_equal(true)
    File.readlink(symlink).must_equal(File.join(install_dir, "v2.40.0", "gh"))
  end

  it "rejects a draft release" do
    symlink, install_dir = gri_scope("draft")
    params = base_params(symlink, install_dir, "v2.40.0")
    STUB.tag_releases["acme/tool@v2.40.0"] = release_json("v2.40.0", ["tool_2.40.0_linux_amd64.tar.gz"], draft: true)

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("draft")
  end

  it "prerelease mode picks the newest non-draft release with assets" do
    symlink, install_dir = gri_scope("prerelease")
    params = base_params(symlink, install_dir)
    params.delete("tag")
    params["prerelease"] = "true"
    STUB.releases_page = [
      release_json("v4.0.0-rc1", ["tool_4.0.0-rc1_linux_amd64.tar.gz"], draft: true),
      release_json("v3.0.0-beta1", ["tool_3.0.0-beta1_linux_amd64.tar.gz"], prerelease: true),
      release_json("v2.40.0", ["tool_2.40.0_linux_amd64.tar.gz"]),
    ]
    STUB.asset_bytes["tool_3.0.0-beta1_linux_amd64.tar.gz"] = gh_targz("prerelease")

    result = PluginSpecHelper.run("github_release_install", params)

    result["changed"].as_bool.must_equal(true)
    result["tag"].as_s.must_equal("v3.0.0-beta1")
  end

  it "prerelease mode fails when the page holds no suitable release" do
    symlink, install_dir = gri_scope("prerelease-none")
    params = base_params(symlink, install_dir)
    params.delete("tag")
    params["prerelease"] = "true"
    STUB.releases_page = [
      release_json("v4.0.0-rc1", ["tool_4.0.0-rc1_linux_amd64.tar.gz"], draft: true),
    ]

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("no non-draft release")
  end

  it "fails when the asset pattern matches no assets, listing what exists" do
    symlink, install_dir = gri_scope("zero-assets")
    params = base_params(symlink, install_dir, "v2.40.0")
    params["asset"] = "tool_*_linux_amd64.tar.gz"
    STUB.tag_releases["acme/tool@v2.40.0"] = release_json("v2.40.0", ["other_thing.tar.gz"])

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("matched no assets")
    result["msg"].as_s.must_include("other_thing.tar.gz")
  end

  it "fails when the asset pattern matches more than one asset" do
    symlink, install_dir = gri_scope("many-assets")
    params = base_params(symlink, install_dir, "v2.40.0")
    params["asset"] = "*"
    STUB.tag_releases["acme/tool@v2.40.0"] = release_json("v2.40.0",
      ["tool_2.40.0_linux_amd64.tar.gz", "tool_2.40.0_linux_arm64.tar.gz"])

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("matched 2 assets")
    result["msg"].as_s.must_include("tool_2.40.0_linux_arm64.tar.gz")
  end

  it "treats ? in the asset pattern as exactly one character" do
    symlink, install_dir = gri_scope("q-pattern")
    params = base_params(symlink, install_dir, "v2.40.0")
    params["asset"] = "tool_?_linux_amd64.tar.gz"
    STUB.tag_releases["acme/tool@v2.40.0"] = release_json("v2.40.0",
      ["tool_x_linux_amd64.tar.gz", "tool_xx_linux_amd64.tar.gz"])
    STUB.asset_bytes["tool_x_linux_amd64.tar.gz"] = gh_targz("q-pattern")

    result = PluginSpecHelper.run("github_release_install", params)

    result["changed"].as_bool.must_equal(true)
    result["asset"].as_s.must_equal("tool_x_linux_amd64.tar.gz")
  end

  # ---- install flow: raw + archives + member selection ----

  it "installs a raw binary asset under the symlink basename with default 0755" do
    symlink, install_dir = gri_scope("raw-binary")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES

    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("installed acme/tool@v1.0.0")
    real = File.join(install_dir, "v1.0.0", "gh")
    File.exists?(real).must_equal(true)
    sha256_hex(File.read(real)).must_equal(sha256_hex(RAW_BYTES))
    File.symlink?(symlink).must_equal(true)
    File.readlink(symlink).must_equal(real)
    (File.info(real).permissions.value & 0o777).must_equal(0o755)
    File.exists?(File.join(install_dir, "v1.0.0", ".krikri_record.json")).must_equal(true)
  end

  it "installs the nested bin/gh member of a tar.gz and ignores the other members" do
    symlink, install_dir = gri_scope("targz")
    params = base_params(symlink, install_dir, "v2.40.0")
    STUB.tag_releases["acme/tool@v2.40.0"] = release_json("v2.40.0", ["tool_2.40.0_linux_amd64.tar.gz"])
    STUB.asset_bytes["tool_2.40.0_linux_amd64.tar.gz"] = gh_targz("targz")

    result = PluginSpecHelper.run("github_release_install", params)

    result["changed"].as_bool.must_equal(true)
    real = File.join(install_dir, "v2.40.0", "gh")
    File.exists?(real).must_equal(true)
    sha256_hex(File.read(real)).must_equal(sha256_hex(GH_BIN_CONTENT))
    (File.info(real).permissions.value & 0o777).must_equal(0o755)
    File.exists?(File.join(install_dir, "v2.40.0", "README.md")).must_equal(false)
  end

  it "honors an explicit binary: member path (basename only is written)" do
    symlink, install_dir = gri_scope("explicit-binary")
    tar_path = PluginSpecHelper.tmp_path("explicit-binary", "t.tar")
    build_tar(tar_path) do |tar|
      tar_add_file(tar, "v1/bin/alpha", "alpha\n")
      tar_add_file(tar, "v1/bin/beta", "beta\n")
    end
    params = base_params(symlink, install_dir, "v1")
    params["asset"] = "*"
    params["binary"] = "v1/bin/beta"
    STUB.tag_releases["acme/tool@v1"] = release_json("v1", ["tool.tar"])
    STUB.asset_bytes["tool.tar"] = File.read(tar_path).to_slice

    result = PluginSpecHelper.run("github_release_install", params)

    result["changed"].as_bool.must_equal(true)
    real = File.join(install_dir, "v1", "beta")
    File.exists?(real).must_equal(true)
    sha256_hex(File.read(real)).must_equal(sha256_hex("beta\n"))
    record = JSON.parse(File.read(File.join(install_dir, "v1", ".krikri_record.json")))
    record["binary"].as_s.must_equal("v1/bin/beta")
  end

  it "fails when the default basename matches no member, listing candidates" do
    _, install_dir = gri_scope("no-member")
    symlink = PluginSpecHelper.tmp_path("no-member", "bin", "tool")
    tar_path = PluginSpecHelper.tmp_path("no-member", "t.tar")
    build_tar(tar_path) do |tar|
      tar_add_file(tar, "x/y", "content\n")
    end
    params = base_params(symlink, install_dir, "v1")
    params["asset"] = "*"
    STUB.tag_releases["acme/tool@v1"] = release_json("v1", ["tool.tar"])
    STUB.asset_bytes["tool.tar"] = File.read(tar_path).to_slice

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("candidates: x/y")
  end

  it "fails when the default basename matches multiple members" do
    symlink, install_dir = gri_scope("ambiguous-member")
    tar_path = PluginSpecHelper.tmp_path("ambiguous-member", "t.tar")
    build_tar(tar_path) do |tar|
      tar_add_file(tar, "dir1/bin/gh", "one\n")
      tar_add_file(tar, "dir2/bin/gh", "two\n")
    end
    params = base_params(symlink, install_dir, "v1")
    params["asset"] = "*"
    STUB.tag_releases["acme/tool@v1"] = release_json("v1", ["tool.tar"])
    STUB.asset_bytes["tool.tar"] = File.read(tar_path).to_slice

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("exactly one match is required")
    result["msg"].as_s.must_include("dir1/bin/gh")
    result["msg"].as_s.must_include("dir2/bin/gh")
  end

  it "installs a DEFLATED zip asset end-to-end" do
    symlink, install_dir = gri_scope("zip")
    params = base_params(symlink, install_dir, "v2.40.0")
    params["asset"] = "tool_*.zip"
    STUB.tag_releases["acme/tool@v2.40.0"] = release_json("v2.40.0", ["tool_2.40.0_linux_amd64.zip"])
    STUB.asset_bytes["tool_2.40.0_linux_amd64.zip"] = gh_zip("zip")

    result = PluginSpecHelper.run("github_release_install", params)

    result["changed"].as_bool.must_equal(true)
    real = File.join(install_dir, "v2.40.0", "gh")
    File.exists?(real).must_equal(true)
    sha256_hex(File.read(real)).must_equal(sha256_hex(GH_BIN_CONTENT))
  end

  it "installs a STORED zip asset end-to-end" do
    _, install_dir = gri_scope("stored-zip")
    symlink = PluginSpecHelper.tmp_path("stored-zip", "bin", "tool")
    params = base_params(symlink, install_dir, "v1.0")
    params["asset"] = "*"
    STUB.tag_releases["acme/tool@v1.0"] = release_json("v1.0", ["tool.zip"])
    STUB.asset_bytes["tool.zip"] = stored_zip("stored-zip")

    result = PluginSpecHelper.run("github_release_install", params)

    result["changed"].as_bool.must_equal(true)
    real = File.join(install_dir, "v1.0", "tool")
    File.exists?(real).must_equal(true)
    sha256_hex(File.read(real)).must_equal(sha256_hex(GH_BIN_CONTENT))
  end

  it "ignores binary: for a raw asset (record stores null)" do
    symlink, install_dir = gri_scope("raw-ignores-binary")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    params["binary"] = "ignored/member"
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES

    result = PluginSpecHelper.run("github_release_install", params)

    result["changed"].as_bool.must_equal(true)
    real = File.join(install_dir, "v1.0.0", "gh")
    File.exists?(real).must_equal(true)
    record = JSON.parse(File.read(File.join(install_dir, "v1.0.0", ".krikri_record.json")))
    record["binary"].raw.nil?.must_equal(true)
  end

  it "treats a misnamed raw .tar.gz as a raw binary (content probe)" do
    symlink, install_dir = gri_scope("misnamed")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool_*_linux_amd64.tar.gz"
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool_1.0.0_linux_amd64.tar.gz"])
    STUB.asset_bytes["tool_1.0.0_linux_amd64.tar.gz"] = RAW_BYTES

    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(true)
    real = File.join(install_dir, "v1.0.0", "gh")
    sha256_hex(File.read(real)).must_equal(sha256_hex(RAW_BYTES))
  end

  it "rejects an archive member escaping the extract dir" do
    _, install_dir = gri_scope("traversal")
    symlink = PluginSpecHelper.tmp_path("traversal", "bin", "evil")
    params = base_params(symlink, install_dir, "v1")
    params["asset"] = "*"
    STUB.tag_releases["acme/tool@v1"] = release_json("v1", ["tool.tar"])
    STUB.asset_bytes["tool.tar"] = hostile_tar("traversal", "../evil")

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("evil")
    Dir.exists?(install_dir).must_equal(false)
  end

  it "rejects an absolute archive member" do
    _, install_dir = gri_scope("abs-member")
    symlink = PluginSpecHelper.tmp_path("abs-member", "bin", "evil")
    params = base_params(symlink, install_dir, "v1")
    params["asset"] = "*"
    STUB.tag_releases["acme/tool@v1"] = release_json("v1", ["tool.tar"])
    STUB.asset_bytes["tool.tar"] = hostile_tar("abs-member", "/abs/evil")

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("evil")
  end

  it "rejects a symlink member in the archive" do
    _, install_dir = gri_scope("symlink-member")
    symlink = PluginSpecHelper.tmp_path("symlink-member", "bin", "link")
    params = base_params(symlink, install_dir, "v1")
    params["asset"] = "*"
    STUB.tag_releases["acme/tool@v1"] = release_json("v1", ["tool.tar"])
    STUB.asset_bytes["tool.tar"] = hostile_tar("symlink-member", "link", flag: '2', link: "/etc/passwd")

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("link")
  end

  # ---- checksums ----

  it "verifies a hex checksum and fails on mismatch" do
    symlink, install_dir = gri_scope("checksum-hex")
    bytes = gh_targz("checksum-hex")
    params = base_params(symlink, install_dir, "v2.40.0")
    STUB.tag_releases["acme/tool@v2.40.0"] = release_json("v2.40.0", ["tool_2.40.0_linux_amd64.tar.gz"])
    STUB.asset_bytes["tool_2.40.0_linux_amd64.tar.gz"] = bytes

    leaked = Dir.glob(File.join(Dir.tempdir, "krikri_gri_asset_*")).size
    params["checksum"] = "sha256:#{sha256_hex(GH_BIN_CONTENT)}"
    result = PluginSpecHelper.run("github_release_install", params)
    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("did not match")
    Dir.exists?(install_dir).must_equal(false)
    Dir.glob(File.join(Dir.tempdir, "krikri_gri_asset_*")).size.must_equal(leaked)

    params["checksum"] = "sha256:#{sha256_hex(bytes)}"
    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(true)
    Dir.glob(File.join(Dir.tempdir, "krikri_gri_asset_*")).size.must_equal(leaked)
  end

  it "verifies via a sidecar checksum URL (sha*sums form)" do
    symlink, install_dir = gri_scope("checksum-sidecar")
    bytes = gh_targz("checksum-sidecar")
    params = base_params(symlink, install_dir, "v2.40.0")
    STUB.tag_releases["acme/tool@v2.40.0"] = release_json("v2.40.0", ["tool_2.40.0_linux_amd64.tar.gz"])
    STUB.asset_bytes["tool_2.40.0_linux_amd64.tar.gz"] = bytes
    STUB.sidecars["sums.txt"] = "#{sha256_hex(bytes)}  tool_2.40.0_linux_amd64.tar.gz\n"
    params["checksum"] = "sha256:#{GRI_BASE}/sidecar/sums.txt"

    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(true)
  end

  it "fails when the sidecar checksum holds no entry for the asset" do
    symlink, install_dir = gri_scope("checksum-missing")
    params = base_params(symlink, install_dir, "v2.40.0")
    STUB.tag_releases["acme/tool@v2.40.0"] = release_json("v2.40.0", ["tool_2.40.0_linux_amd64.tar.gz"])
    STUB.asset_bytes["tool_2.40.0_linux_amd64.tar.gz"] = gh_targz("checksum-missing")
    STUB.sidecars["sums.txt"] = "deadbeefdeadbeef  something-else.tar.gz\n"
    params["checksum"] = "sha256:#{GRI_BASE}/sidecar/sums.txt"

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("Unable to find a checksum")
  end

  it "rejects an invalid checksum format" do
    symlink, install_dir = gri_scope("checksum-bad-format")
    params = base_params(symlink, install_dir, "v2.40.0")
    params["checksum"] = "sha256:not!hex"

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("The checksum format is invalid")
  end

  # ---- idempotency / fast path ----

  it "makes zero HTTP requests on a pinned-tag fast path re-run" do
    symlink, install_dir = gri_scope("fast-path")
    params = base_params(symlink, install_dir, "v2.40.0")
    STUB.tag_releases["acme/tool@v2.40.0"] = release_json("v2.40.0", ["tool_2.40.0_linux_amd64.tar.gz"])
    STUB.asset_bytes["tool_2.40.0_linux_amd64.tar.gz"] = gh_targz("fast-path")

    first = PluginSpecHelper.run("github_release_install", params)
    first["changed"].as_bool.must_equal(true)
    STUB.requests.clear

    second = PluginSpecHelper.run("github_release_install", params)

    second["changed"].as_bool.must_equal(false)
    second["msg"].as_s.must_equal("ok")
    STUB.count.must_equal(0)
  end

  it "invalidates the record when repo: changes" do
    symlink, install_dir = gri_scope("repo-change")
    params = base_params(symlink, install_dir, "v1")
    params["asset"] = "*"
    STUB.tag_releases["acme/tool@v1"] = release_json("v1", ["tool.tar"])
    STUB.tag_releases["acme/other@v1"] = release_json("v1", ["tool.tar"])
    STUB.asset_bytes["tool.tar"] = gh_targz("repo-change")

    PluginSpecHelper.run("github_release_install", params)
    params["repo"] = "acme/other"
    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_equal("installed acme/other@v1")
  end

  it "reports attribute drift on the fast path as changed" do
    symlink, install_dir = gri_scope("attr-drift")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES
    PluginSpecHelper.run("github_release_install", params)
    real = File.join(install_dir, "v1.0.0", "gh")
    File.chmod(real, 0o644)
    STUB.requests.clear

    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("updated attributes")
    (File.info(real).permissions.value & 0o777).must_equal(0o755)
    STUB.count.must_equal(0)
  end

  it "check mode reports default-mode drift on the binary honestly" do
    symlink, install_dir = gri_scope("check-drift")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES
    PluginSpecHelper.run("github_release_install", params)
    real = File.join(install_dir, "v1.0.0", "gh")
    File.chmod(real, 0o644)

    params["_ansible_check_mode"] = "true"
    result = PluginSpecHelper.run("github_release_install", params)

    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("would update attributes")
    (File.info(real).permissions.value & 0o777).must_equal(0o644)
  end

  it "falls through to a real run when the record is malformed" do
    symlink, install_dir = gri_scope("bad-record")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES
    PluginSpecHelper.run("github_release_install", params)
    record = File.join(install_dir, "v1.0.0", ".krikri_record.json")
    File.write(record, "{not json")
    STUB.requests.clear

    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(true)
    (STUB.count > 0).must_equal(true)
  end

  it "re-resolves latest and upgrades to a newer release, retaining the old dir" do
    symlink, install_dir = gri_scope("latest-upgrade")
    params = base_params(symlink, install_dir)
    params.delete("tag")
    STUB.latest_release = release_json("v1.0.0", ["tool_1.0.0_linux_amd64.tar.gz"])
    STUB.asset_bytes["tool_1.0.0_linux_amd64.tar.gz"] = gh_targz("latest-upgrade")
    PluginSpecHelper.run("github_release_install", params)

    STUB.latest_release = release_json("v2.0.0", ["tool_2.0.0_linux_amd64.tar.gz"])
    STUB.asset_bytes["tool_2.0.0_linux_amd64.tar.gz"] = gh_targz("latest-upgrade")
    params["_ansible_diff"] = "true"
    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(true)
    result["tag"].as_s.must_equal("v2.0.0")
    File.readlink(symlink).must_equal(File.join(install_dir, "v2.0.0", "gh"))
    Dir.exists?(File.join(install_dir, "v1.0.0")).must_equal(true)
    # The diff shows the tag the symlink resolved to BEFORE the upgrade.
    result["diff"].to_json.includes?("v1.0.0").must_equal(true)
    result["diff"].to_json.includes?("v2.0.0").must_equal(true)
  end

  it "stays ok when latest re-resolves to the converged record" do
    symlink, install_dir = gri_scope("latest-converged")
    params = base_params(symlink, install_dir)
    params.delete("tag")
    STUB.latest_release = release_json("v2.40.0", ["tool_2.40.0_linux_amd64.tar.gz"])
    STUB.asset_bytes["tool_2.40.0_linux_amd64.tar.gz"] = gh_targz("latest-converged")
    PluginSpecHelper.run("github_release_install", params)

    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("ok")
    (STUB.count > 0).must_equal(true)
  end

  # ---- state=absent ----

  it "removes the symlink, all versioned dirs and records (tag: ignored)" do
    symlink, install_dir = gri_scope("absent-total")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.tag_releases["acme/tool@v2.0.0"] = release_json("v2.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES
    PluginSpecHelper.run("github_release_install", params)
    params["tag"] = "v2.0.0"
    PluginSpecHelper.run("github_release_install", params)
    Dir.exists?(File.join(install_dir, "v1.0.0")).must_equal(true)
    Dir.exists?(File.join(install_dir, "v2.0.0")).must_equal(true)

    params["state"] = "absent"
    params["tag"] = "v9-ignored"
    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("removed")
    result["tag"].as_s.must_equal("-")
    File.symlink?(symlink).must_equal(false)
    Dir.exists?(File.join(install_dir, "v1.0.0")).must_equal(false)
    Dir.exists?(File.join(install_dir, "v2.0.0")).must_equal(false)
  end

  it "is ok on a second absent run" do
    symlink, install_dir = gri_scope("absent-twice")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    params["state"] = "absent"
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES
    PluginSpecHelper.run("github_release_install", params)

    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(false)
    result["msg"].as_s.must_equal("ok")
  end

  it "removes owned dirs via the record scan when the symlink is gone" do
    symlink, install_dir = gri_scope("absent-scan")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES
    PluginSpecHelper.run("github_release_install", params)
    File.delete(symlink)

    params["state"] = "absent"
    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(true)
    Dir.exists?(File.join(install_dir, "v1.0.0")).must_equal(false)
  end

  it "does no network in either absent branch" do
    symlink, install_dir = gri_scope("absent-no-network")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES
    PluginSpecHelper.run("github_release_install", params)

    params["state"] = "absent"
    params["_api_base"] = "http://127.0.0.1:1"
    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(true)
  end

  # ---- check mode ----

  it "check mode resolves via the API, writes nothing, reports changed" do
    symlink, install_dir = gri_scope("check-mode")
    params = base_params(symlink, install_dir, "v2.40.0")
    params["_ansible_check_mode"] = "true"
    STUB.tag_releases["acme/tool@v2.40.0"] = release_json("v2.40.0", ["tool_2.40.0_linux_amd64.tar.gz"])
    STUB.asset_bytes["tool_2.40.0_linux_amd64.tar.gz"] = gh_targz("check-mode")

    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("would install")
    (STUB.count > 0).must_equal(true)
    File.symlink?(symlink).must_equal(false)
    Dir.exists?(install_dir).must_equal(false)
  end

  it "check-mode absent removes nothing" do
    symlink, install_dir = gri_scope("check-mode-absent")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES
    PluginSpecHelper.run("github_release_install", params)

    params["state"] = "absent"
    params["_ansible_check_mode"] = "true"
    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("would remove")
    File.symlink?(symlink).must_equal(true)
    Dir.exists?(File.join(install_dir, "v1.0.0")).must_equal(true)
  end

  # ---- symlink guards ----

  it "fails when a regular file sits at the symlink path, without clobbering" do
    symlink, install_dir = gri_scope("regular-file")
    Dir.mkdir_p(File.dirname(symlink))
    File.write(symlink, "precious\n")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES

    result = PluginSpecHelper.run("github_release_install", params)

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("is not a symlink")
    File.read(symlink).must_equal("precious\n")
    # The guard runs before any download or filesystem write.
    Dir.exists?(install_dir).must_equal(false)
  end

  it "repoints an existing unrelated symlink" do
    symlink, install_dir = gri_scope("repoint")
    Dir.mkdir_p(File.dirname(symlink))
    File.symlink("/nonexistent-old-target", symlink)
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES

    result = PluginSpecHelper.run("github_release_install", params)
    result["changed"].as_bool.must_equal(true)
    File.readlink(symlink).must_equal(File.join(install_dir, "v1.0.0", "gh"))
  end

  it "strips the Bearer token on the asset-download redirect hop" do
    symlink, install_dir = gri_scope("redirect-auth")
    params = base_params(symlink, install_dir, "v1")
    params["asset"] = "*"
    params["github_token"] = "stub-token-value"
    STUB.tag_releases["acme/tool@v1"] = JSON.parse(%({"tag_name": "v1", "draft": false, "prerelease": false, "assets": [{"name": "tool", "browser_download_url": "#{GRI_BASE}/redirect/tool"}]}))
    STUB.asset_bytes["tool"] = RAW_BYTES

    result = PluginSpecHelper.run("github_release_install", params)

    result["changed"].as_bool.must_equal(true)
    STUB.requests.must_include("GET /redirect/tool")
    STUB.requests.must_include("GET /assets/tool")
    redirect_idx = STUB.requests.index("GET /redirect/tool") || 0
    asset_idx = STUB.requests.index("GET /assets/tool") || 0
    STUB.auths[redirect_idx].must_equal("Bearer stub-token-value")
    STUB.auths[asset_idx].nil?.must_equal(true)
  end

  it "registers the krikri.github_release_install FQCN as the bare extension name" do
    Krikri::PlaybookParser::MODULE_ALIASES["krikri.github_release_install"]?.must_equal "github_release_install"
    Krikri::PlaybookParser::BARE_EXTENSION_MODULES.includes?("github_release_install").must_equal(true)
  end

  it "leaves a symlink pointing outside install_dir alone (absent)" do
    symlink, install_dir = gri_scope("absent-outside")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES
    PluginSpecHelper.run("github_release_install", params)
    outside = PluginSpecHelper.tmp_path("absent-outside", "elsewhere")
    File.write(outside, "x")
    File.delete(symlink)
    File.symlink(outside, symlink)

    params["state"] = "absent"
    result = PluginSpecHelper.run("github_release_install", params)

    result["changed"].as_bool.must_equal(true)
    Dir.exists?(File.join(install_dir, "v1.0.0")).must_equal(false)
    File.symlink?(symlink).must_equal(true)
    File.readlink(symlink).must_equal(outside)
  end

  it "removes the symlink's target dir on absent even without a record" do
    symlink, install_dir = gri_scope("absent-no-record")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES
    PluginSpecHelper.run("github_release_install", params)
    File.delete(File.join(install_dir, "v1.0.0", ".krikri_record.json"))

    params["state"] = "absent"
    result = PluginSpecHelper.run("github_release_install", params)

    result["changed"].as_bool.must_equal(true)
    Dir.exists?(File.join(install_dir, "v1.0.0")).must_equal(false)
    File.symlink?(symlink).must_equal(false)
  end

  it "sends no Authorization header for an empty github_token" do
    symlink, install_dir = gri_scope("empty-token")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    params["github_token"] = ""
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES

    result = PluginSpecHelper.run("github_release_install", params)

    result["changed"].as_bool.must_equal(true)
    STUB.auths.each { |auth| auth.nil?.must_equal(true) }
  end

  it "selects a member through a dot-component binary path (shared normalization)" do
    _, install_dir = gri_scope("dot-binary")
    symlink = PluginSpecHelper.tmp_path("dot-binary", "bin", "tool")
    tar_path = PluginSpecHelper.tmp_path("dot-binary", "t.tar")
    build_tar(tar_path) do |tar|
      tar_add_file(tar, "x/./bin/tool", "tool\n")
    end
    params = base_params(symlink, install_dir, "v1")
    params["asset"] = "*"
    params["binary"] = "x/./bin/tool"
    STUB.tag_releases["acme/tool@v1"] = release_json("v1", ["tool.tar"])
    STUB.asset_bytes["tool.tar"] = File.read(tar_path).to_slice

    result = PluginSpecHelper.run("github_release_install", params)

    result["changed"].as_bool.must_equal(true)
    real = File.join(install_dir, "v1", "tool")
    File.exists?(real).must_equal(true)
    sha256_hex(File.read(real)).must_equal(sha256_hex("tool\n"))
  end

  it "falls back to the default timeout for an explicit null" do
    symlink, install_dir = gri_scope("null-timeout")
    params = base_params(symlink, install_dir, "v1.0.0")
    params["asset"] = "tool"
    params["timeout"] = marked("null")
    STUB.tag_releases["acme/tool@v1.0.0"] = release_json("v1.0.0", ["tool"])
    STUB.asset_bytes["tool"] = RAW_BYTES

    result = PluginSpecHelper.run("github_release_install", params)

    result["changed"].as_bool.must_equal(true)
  end
end
