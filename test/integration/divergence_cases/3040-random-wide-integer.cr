describe "divergence corpus" do
  it "replays 3040-random-wide-integer" do
    expected, actual, report = divergence_transcripts(3040, "random-wide-integer")
    assert_equal(expected, actual, report)
  end
end
