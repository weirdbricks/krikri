describe "divergence corpus" do
  it "replays 2935-copy-missing-controller-src" do
    expected, actual, report = divergence_transcripts(2935, "copy-missing-controller-src")
    assert_equal(expected, actual, report)
  end
end
