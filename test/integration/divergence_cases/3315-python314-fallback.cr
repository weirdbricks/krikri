describe "divergence corpus" do
  it "replays 3315-python314-fallback" do
    expected, actual, report = divergence_transcripts(3315, "python314-fallback")
    assert_equal(expected, actual, report)
  end
end
