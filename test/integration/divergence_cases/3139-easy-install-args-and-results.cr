describe "divergence corpus" do
  it "replays 3139-easy-install-args-and-results" do
    expected, actual, report = divergence_transcripts(3139, "easy-install-args-and-results")
    assert_equal(expected, actual, report)
  end
end
