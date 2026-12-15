describe "divergence corpus" do
  it "replays 2906-omit-in-container" do
    expected, actual, report = divergence_transcripts(2906, "omit-in-container")
    assert_equal(expected, actual, report)
  end
end
