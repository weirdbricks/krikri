require "../minitest_helper"
require "../../src/krikri/lookups/file_parse_lookups"

private alias Csvfile = Krikri::Lookups::FileParseLookups::Csvfile

describe "shared csvfile lookup plugin" do
  it "defaults to TAB, honours delimiter/col/keycol/default and every term" do
    path = PluginSpecHelper.tmp_path("shared_csvfile_test.csv")
    File.write(path, "name,color\na,red\nb,blue\n")
    resolve = ->(file : String) { file }

    Csvfile.run(["a file=#{path} col=1"], {} of String => String?, &resolve).must_equal([] of String)
    Csvfile.run(["a file=#{path} delimiter=, col=1"], {} of String => String?, &resolve).must_equal(["red"])
    Csvfile.run(["zz file=#{path} delimiter=, default=none"], {} of String => String?, &resolve).must_equal(["none"])
    Csvfile.run(["red file=#{path} delimiter=, keycol=1 col=0"], {} of String => String?, &resolve).must_equal(["a"])
    Csvfile.run(
      ["a file=#{path} delimiter=, col=1", "b file=#{path} delimiter=, col=1"],
      {} of String => String?, &resolve).must_equal(["red", "blue"])
    File.delete(path)
  end

  it "parses quoted fields and raises list index out of range for a short row" do
    path = PluginSpecHelper.tmp_path("shared_csvfile_quoted.csv")
    File.write(path, %(a,"x,y",z\n))
    resolve = ->(file : String) { file }
    Csvfile.run(["a file=#{path} delimiter=, col=1"], {} of String => String?, &resolve).must_equal(["x,y"])
    ex = assert_raises(Krikri::Lookups::FileParseLookups::Error) do
      Csvfile.run(["a file=#{path} delimiter=, col=5"], {} of String => String?, &resolve)
    end
    ex.message.to_s.must_equal("list index out of range")
    File.delete(path)
  end
end
