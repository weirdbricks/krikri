describe "divergence corpus" do
  it "replays 3141-find-arg-validation" do
    expected, actual, report = divergence_transcripts(3141, "find-arg-validation")
    assert_equal(expected, actual, report)
  end
end
