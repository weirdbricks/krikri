describe "divergence corpus" do
  it "replays 2633-meta-skip-dump" do
    expected, actual, report = divergence_transcripts(2633, "meta-skip-dump")
    assert_equal(expected, actual, report)
  end
end
