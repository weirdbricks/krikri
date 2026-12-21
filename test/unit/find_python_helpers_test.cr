require "../minitest_helper"
require "../../src/krikri/plugin_helpers/python_fnmatch"
require "../../src/krikri/plugin_helpers/python_path"

describe Krikri::PluginHelpers::PythonFnmatch do
  it "matches Python's fnmatchcase dialect including [!seq] negation and bracket ranges" do
    Krikri::PluginHelpers::PythonFnmatch.matches?("top.txt", "*.txt").must_equal(true)
    Krikri::PluginHelpers::PythonFnmatch.matches?("top.txt", "top.?xt").must_equal(true)
    Krikri::PluginHelpers::PythonFnmatch.matches?("top.txt", "[!s]*").must_equal(true)
    Krikri::PluginHelpers::PythonFnmatch.matches?("sub", "[!s]*").must_equal(false)
    Krikri::PluginHelpers::PythonFnmatch.matches?("a]c", "[]a]*").must_equal(true)
    Krikri::PluginHelpers::PythonFnmatch.matches?("a", "[a-]").must_equal(true)
    Krikri::PluginHelpers::PythonFnmatch.matches?("-", "[a-]").must_equal(true)
    Krikri::PluginHelpers::PythonFnmatch.matches?("[", "[[]").must_equal(true)
    Krikri::PluginHelpers::PythonFnmatch.matches?("^", "[^a]").must_equal(true)
    Krikri::PluginHelpers::PythonFnmatch.matches?("b", "[^a]").must_equal(false)
    Krikri::PluginHelpers::PythonFnmatch.matches?("a-c", "[-a]*").must_equal(true)
    Krikri::PluginHelpers::PythonFnmatch.matches?("a.c", "a.c").must_equal(true)
    Krikri::PluginHelpers::PythonFnmatch.matches?("abc", "a?c").must_equal(true)
    Krikri::PluginHelpers::PythonFnmatch.matches?("a[b", "a[b").must_equal(true)
    Krikri::PluginHelpers::PythonFnmatch.matches?("z", "[z-a]*").must_equal(false)
  end
end

describe Krikri::PluginHelpers::PythonPath do
  it "mirrors os.path.normpath including the exactly-two-leading-slashes rule" do
    Krikri::PluginHelpers::PythonPath.normpath("").must_equal(".")
    Krikri::PluginHelpers::PythonPath.normpath("//a/b").must_equal("//a/b")
    Krikri::PluginHelpers::PythonPath.normpath("///a/b").must_equal("/a/b")
    Krikri::PluginHelpers::PythonPath.normpath("a//b").must_equal("a/b")
    Krikri::PluginHelpers::PythonPath.normpath("./a").must_equal("a")
    Krikri::PluginHelpers::PythonPath.normpath("a/../b").must_equal("b")
    Krikri::PluginHelpers::PythonPath.normpath("../a").must_equal("../a")
    Krikri::PluginHelpers::PythonPath.normpath("//../a").must_equal("//a")
    Krikri::PluginHelpers::PythonPath.normpath("a/").must_equal("a")
  end
end
