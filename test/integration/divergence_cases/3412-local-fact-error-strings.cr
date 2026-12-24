describe "divergence corpus" do
  it "replays 3412-local-fact-error-strings" do
    expected, actual, report = divergence_transcripts(3412, "local-fact-error-strings")
    assert_equal(expected, actual, report)
  end
end
