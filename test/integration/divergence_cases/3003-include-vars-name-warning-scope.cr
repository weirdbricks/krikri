describe "divergence corpus" do
  it "replays 3003-include-vars-name-warning-scope" do
    expected, actual, report = divergence_transcripts(3003, "include-vars-name-warning-scope")
    assert_equal(expected, actual, report)
  end
end
