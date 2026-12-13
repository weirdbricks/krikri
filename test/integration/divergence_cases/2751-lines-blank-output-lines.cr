describe "divergence corpus" do
  it "replays 2751-lines-blank-output-lines" do
    expected, actual, report = divergence_transcripts(2751, "lines-blank-output-lines")
    assert_equal(expected, actual, report)
  end
end
