describe "divergence corpus" do
  it "replays 3891-omit-binary-op-wordings" do
    expected, actual, report = divergence_transcripts(3891, "omit-binary-op-wordings")
    assert_equal(expected, actual, report)
  end
end
