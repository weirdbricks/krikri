describe "divergence corpus" do
  it "replays 2972-short-circuited-embedded-constant-warning" do
    expected, actual, report = divergence_transcripts(2972, "short-circuited-embedded-constant-warning")
    assert_equal(expected, actual, report)
  end
end
