describe "divergence corpus" do
  it "replays 3630-display-invalid-utf8-run" do
    expected, actual, report = divergence_transcripts(3630, "display-invalid-utf8-run")
    assert_equal(expected, actual, report)
  end
end
