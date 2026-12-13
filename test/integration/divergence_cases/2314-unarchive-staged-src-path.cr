describe "divergence corpus" do
  it "replays 2314-unarchive-staged-src-path" do
    expected, actual, report = divergence_transcripts(2314, "unarchive-staged-src-path")
    assert_equal(expected, actual, report)
  end
end
