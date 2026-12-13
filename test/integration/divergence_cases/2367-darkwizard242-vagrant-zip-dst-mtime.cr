describe "divergence corpus" do
  it "replays 2367-darkwizard242-vagrant-zip-dst-mtime" do
    expected, actual, report = divergence_transcripts(2367, "darkwizard242-vagrant-zip-dst-mtime")
    assert_equal(expected, actual, report)
  end
end
