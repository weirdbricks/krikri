describe "divergence corpus" do
  it "replays 2892-none-as-empty-sequence" do
    expected, actual, report = divergence_transcripts(2892, "none-as-empty-sequence")
    assert_equal(expected, actual, report)
  end
end
