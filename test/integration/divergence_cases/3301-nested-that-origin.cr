describe "divergence corpus" do
  it "replays 3301-nested-that-origin" do
    expected, actual, report = divergence_transcripts(3301, "nested-that-origin")
    assert_equal(expected, actual, report)
  end
end
