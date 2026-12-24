describe "divergence corpus" do
  it "replays 3505-named-range-endpoint" do
    expected, actual, report = divergence_transcripts(3505, "named-range-endpoint")
    assert_equal(expected, actual, report)
  end
end
