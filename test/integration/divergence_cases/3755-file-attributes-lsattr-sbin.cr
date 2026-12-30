describe "divergence corpus" do
  it "replays 3755-file-attributes-lsattr-sbin" do
    expected, actual, report = divergence_transcripts(3755, "file-attributes-lsattr-sbin")
    assert_equal(expected, actual, report)
  end
end
