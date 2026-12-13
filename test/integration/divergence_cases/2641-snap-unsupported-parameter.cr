describe "divergence corpus" do
  it "replays 2641-snap-unsupported-parameter" do
    expected, actual, report = divergence_transcripts(2641, "snap-unsupported-parameter")
    assert_equal(expected, actual, report)
  end
end
