describe "divergence corpus" do
  it "replays 3898-log-pow-nan" do
    expected, actual, report = divergence_transcripts(3898, "log-pow-nan")
    assert_equal(expected, actual, report)
  end
end
