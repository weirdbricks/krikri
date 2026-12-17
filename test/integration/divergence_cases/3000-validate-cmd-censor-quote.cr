describe "divergence corpus" do
  it "replays 3000-validate-cmd-censor-quote" do
    expected, actual, report = divergence_transcripts(3000, "validate-cmd-censor-quote")
    assert_equal(expected, actual, report)
  end
end
