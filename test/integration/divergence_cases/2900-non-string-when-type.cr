describe "divergence corpus" do
  it "replays 2900-non-string-when-type" do
    expected, actual, report = divergence_transcripts(2900, "non-string-when-type")
    assert_equal(expected, actual, report)
  end
end
