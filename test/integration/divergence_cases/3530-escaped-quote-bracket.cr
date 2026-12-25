describe "divergence corpus" do
  it "replays 3530-escaped-quote-bracket" do
    expected, actual, report = divergence_transcripts(3530, "escaped-quote-bracket")
    assert_equal(expected, actual, report)
  end
end
