describe "divergence corpus" do
  it "replays 3106-unarchive-src-expansion" do
    expected, actual, report = divergence_transcripts(3106, "unarchive-src-expansion")
    assert_equal(expected, actual, report)
  end
end
