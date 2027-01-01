describe "divergence corpus" do
  it "replays 3915-line-statement-prefix" do
    expected, actual, report = divergence_transcripts(3915, "line-statement-prefix")
    assert_equal(expected, actual, report)
  end
end
