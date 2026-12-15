describe "divergence corpus" do
  it "replays 2861-unvault-plain-file" do
    expected, actual, report = divergence_transcripts(2861, "unvault-plain-file")
    assert_equal(expected, actual, report)
  end
end
