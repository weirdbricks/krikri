describe "divergence corpus" do
  it "replays 3717-escaped-quote-comparison" do
    expected, actual, report = divergence_transcripts(3717, "escaped-quote-comparison")
    assert_equal(expected, actual, report)
  end
end
