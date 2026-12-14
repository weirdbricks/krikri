require "../minitest_helper"

# Issue #2779. real ansible has NO cycle guard on import_playbook: a
# playbook that imports itself (directly or through a chain) recurses until
# CPython's recursion limit trips, and the run dies with
#   [ERROR]: Unexpected Exception, this is probably a bug: maximum recursion
#   depth exceeded
# followed by a ~2660-line Python traceback (deepcopy frames of the
# release's stdlib) and rc=250 (live-verified vs ansible-core 2.21.6).
#
# That transcript is Python frames of the release and its interpreter, so
# it cannot be pinned as a divergence corpus recording the way the other
# import_playbook cases are (a recording's Python path and repeat count
# would only replay where it was captured). This plain regression test
# pins the observable half instead: the [ERROR] line and rc=250, not a
# Crystal stack overflow (SIGSEGV/139) as krikri used to produce.
private PROJECT_ROOT_2779 = File.expand_path("../..", __DIR__)
private RECURSION_BINARY  = File.join(PROJECT_ROOT_2779, "bin", "krikri-playbook")
private RECURSION_ERROR   = "Unexpected Exception, this is probably a bug: maximum recursion depth exceeded"

# The playbook files are written in document order; the first is the entry.
private def run_self_import(name : String, files : Hash(String, String)) : {Int32, String}
  dir = PluginSpecHelper.tmp_path("import-recursion-#{name}-#{Random::Secure.hex(4)}")
  FileUtils.mkdir_p(dir)
  files.each { |file, content| File.write(File.join(dir, file), content) }
  stderr = IO::Memory.new
  status = Process.run(RECURSION_BINARY, ["-i", "localhost,", files.keys.first],
    output: Process::Redirect::Close, error: stderr, chdir: dir)
  {status.exit_code, stderr.to_s}
end

describe "import_playbook recursion guard" do
  it "aborts a self-importing playbook like real ansible instead of crashing" do
    exit_code, stderr = run_self_import("self", {"site.yml" => "- import_playbook: site.yml\n"})
    stderr.must_include("[ERROR]: #{RECURSION_ERROR}")
    exit_code.must_equal(250)
  end

  it "aborts a two-file import cycle like real ansible instead of crashing" do
    exit_code, stderr = run_self_import("cycle", {
      "one.yml" => "- import_playbook: two.yml\n",
      "two.yml" => "- import_playbook: one.yml\n",
    })
    stderr.must_include("[ERROR]: #{RECURSION_ERROR}")
    exit_code.must_equal(250)
  end
end
