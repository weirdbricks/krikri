require "../minitest_helper"
require "../../src/krikri/base_plugin"
require "../../src/krikri/plugin_helpers/apt_deb_install"

# Issue #3518: the deb: install machinery used to re-probe per deb in a
# comma-separated list. All metadata-derivable status/candidate probes
# and version comparisons now batch across the whole list, architectures
# read in one round trip, and the breaks status-db probe is cached for
# the run.
private class AptDebBatchProbe < Krikri::BasePlugin
  include Krikri::AptDebInstall

  alias ExecResult = NamedTuple(exit_code: Int32, stdout: String, stderr: String)

  @omit_cache_updated = false
  @check_mode : Bool = false
  @dpkg_status_memo : Hash(String, {Bool, String?, String})? = nil
  @apt_candidate_memo : Hash(String, {Bool, String?})? = nil
  @apt_policy_memo : Hash(String, {Int32, String})? = nil
  getter calls = [] of String

  def initialize(config : JSON::Any, @handler : Proc(String, ExecResult))
    super(config)
  end

  def execute : Krikri::PluginResult
    Krikri::PluginResult.new(changed: false, failed: false)
  end

  def install_debs(debs : String, lock_timeout : Int32 = 60) : Krikri::PluginResult
    install_deb_files(debs, lock_timeout)
  end

  protected def remote_exec(command : String, timeout : Int32? = nil, force_shell : Bool = false, extra_env : Hash(String, String)? = nil, chdir : String? = nil, argv : Array(String)? = nil) : ExecResult
    @calls << command
    @handler.call(command)
  end

  private def handle_install(packages : Array(String), changed : Bool, lock_timeout : Int32, build_dep : Bool = false, fixed_state : Bool = false, deb_deps : Bool = false) : Krikri::PluginResult
    raise "unexpected handle_install in apt deb batch probe: #{packages.inspect}"
  end

  private def apt_environment_prefix : String
    "DEBIAN_FRONTEND=noninteractive"
  end

  private def apt_mark_bin : String
    ""
  end

  private def split_name_version(pkg : String) : {String, String, String?}
    idx = pkg.index('=')
    return {pkg, "", nil} unless idx
    if idx > 0 && pkg[idx - 1] == '>'
      {pkg[0...(idx - 1)], ">=", pkg[(idx + 1)..]}
    else
      {pkg[0...idx], "=", pkg[(idx + 1)..]}
    end
  end
end

private def minimal_deb(path : String) : String
  header = String.build do |io|
    io << "control.tar".ljust(16)
    io << "0".ljust(12)
    io << "0".ljust(6)
    io << "0".ljust(6)
    io << "100644".ljust(8)
    io << "0".ljust(10)
    io << "`\n"
  end
  File.write(path, "!<arch>\n" + header)
  path
end

private def batch_probe(handler : Proc(String, AptDebBatchProbe::ExecResult), params = {} of String => String) : AptDebBatchProbe
  config = JSON.parse("{\"host\":{\"name\":\"localhost\",\"user\":\"root\",\"port\":22},\"params\":#{params.to_json},\"vars\":{}}")
  AptDebBatchProbe.new(config, handler)
end

private def batch_deb_fields(dir : String, name : String) : String
  path = File.join(dir, "#{name}.deb")
  minimal_deb(path)
  path
end

private def default_batch_handler(fields_by_path : Hash(String, String),
                                  installed : Hash(String, String) = {} of String => String,
                                  compare_true : Proc(String, String, String, Bool) = ->(_a : String, _op : String, _b : String) { false }) : Proc(String, AptDebBatchProbe::ExecResult)
  ->(cmd : String) do
    if cmd.starts_with?("dpkg-deb -f ")
      field_text = fields_by_path.find { |path, _| cmd.includes?(path) }.try(&.[1]) || ""
      {exit_code: 0, stdout: field_text, stderr: ""}
    elsif cmd.includes?("${Version} ${binary:Package}")
      lines = installed.map { |name, ver| "ii #{ver} #{name}" }.join("\n")
      {exit_code: 0, stdout: lines.empty? ? "" : lines + "\n", stderr: ""}
    elsif cmd.includes?("${Conflicts}")
      {exit_code: 0, stdout: "", stderr: ""}
    elsif cmd.starts_with?("dpkg --print-architecture")
      {exit_code: 0, stdout: "amd64\n==KRIKRI-FOREIGN-ARCHS==\n", stderr: ""}
    elsif cmd.starts_with?("dpkg --compare-versions")
      lines = cmd.scan(/dpkg --compare-versions '([^']*)' '([^']*)' '([^']*)'/).map_with_index do |match, i|
        verdict = compare_true.call(match[1], match[2], match[3]) ? 'Y' : 'N'
        "K#{i}=#{verdict}"
      end
      {exit_code: 0, stdout: lines.join("\n") + (lines.empty? ? "" : "\n"), stderr: ""}
    elsif cmd.includes?("==KRIKRI-POLICY==")
      out = String.build do |io|
        cmd.scan(/==KRIKRI-POLICY== ([^']+)/) do |match|
          name = match[1].strip
          io << "==KRIKRI-POLICY== #{name}\n"
          io << "#{name}:\n  Installed: (none)\n  Candidate: 1.0\n  Version table:\n"
        end
      end
      {exit_code: 0, stdout: out, stderr: ""}
    elsif cmd.includes?(" -i ")
      {exit_code: 0, stdout: "Setting up test package\n", stderr: ""}
    else
      {exit_code: 0, stdout: "", stderr: ""}
    end
  end
end

describe "apt deb install batching (issue 3518)" do
  it "probes statuses, candidates and comparisons once across a multi-deb list" do
    dir = PluginSpecHelper.tmp_path("apt-deb-batch")
    Dir.mkdir_p(dir)
    deb_a = batch_deb_fields(dir, "a")
    deb_b = batch_deb_fields(dir, "b")
    fields = {
      deb_a => "Package: pkg-a\nVersion: 1.0\nArchitecture: all\nRecommends: rec-a (>= 1.0)\n",
      deb_b => "Package: pkg-b\nVersion: 1.0\nArchitecture: all\nRecommends: rec-b (>= 1.0)\n",
    }
    handler = default_batch_handler(fields)
    probe = batch_probe(handler, {"install_recommends" => "true"})

    result = probe.install_debs("#{deb_a},#{deb_b}")

    result.failed?.must_equal(false)
    result.changed?.must_equal(true)

    status_calls = probe.calls.select { |cmd| cmd.includes?("${Version} ${binary:Package}") }
    status_calls.size.must_equal(1)
    status_calls.first.must_include("pkg-a")
    status_calls.first.must_include("pkg-b")
    status_calls.first.must_include("rec-a")
    status_calls.first.must_include("rec-b")

    policy_calls = probe.calls.select { |cmd| cmd.includes?("==KRIKRI-POLICY==") }
    policy_calls.size.must_equal(1)
    policy_calls.first.must_include("rec-a")
    policy_calls.first.must_include("rec-b")

    compare_calls = probe.calls.select { |cmd| cmd.starts_with?("dpkg --compare-versions") }
    compare_calls.size.must_equal(1)

    arch_calls = probe.calls.select { |cmd| cmd.starts_with?("dpkg --print-architecture") }
    arch_calls.size.must_equal(1)

    breaks_calls = probe.calls.select { |cmd| cmd.includes?("${Conflicts}") }
    breaks_calls.size.must_equal(1)
  end

  it "keeps the later-version early exit ahead of a later deb's missing Architecture" do
    dir = PluginSpecHelper.tmp_path("apt-deb-batch-early")
    Dir.mkdir_p(dir)
    deb_a = batch_deb_fields(dir, "a")
    deb_b = batch_deb_fields(dir, "b")
    fields = {
      deb_a => "Package: pkg-a\nVersion: 1.0\nArchitecture: all\n",
      deb_b => "Package: pkg-b\nVersion: 1.0\n",
    }
    handler = default_batch_handler(fields, installed: {"pkg-a" => "2.0"},
      compare_true: ->(a : String, op : String, b : String) { a == "2.0" && op == ">" && b == "1.0" })
    probe = batch_probe(handler)

    result = probe.install_debs("#{deb_a},#{deb_b}")

    result.failed?.must_equal(true)
    result.msg.must_equal("A later version is already installed")
    probe.calls.any? { |cmd| cmd.includes?(" -i ") }.must_equal(false)
  end

  it "returns a missing Package metadata failure before probing the target" do
    dir = PluginSpecHelper.tmp_path("apt-deb-batch-missing-package")
    Dir.mkdir_p(dir)
    deb_a = batch_deb_fields(dir, "a")
    fields = {deb_a => ""}
    probe = batch_probe(default_batch_handler(fields))

    result = probe.install_debs(deb_a)

    result.failed?.must_equal(true)
    result.msg.must_equal("Unable to install package: 'Package'")
    probe.calls.any? { |cmd| cmd.includes?("dpkg-query") }.must_equal(false)
  end
end
