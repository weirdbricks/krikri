describe "divergence corpus" do
  it "replays 3811-pow-missing-exponent" do
    expected, actual, report = divergence_transcripts(3811, "pow-missing-exponent")
    assert_equal(expected, actual, report)
  end
end
