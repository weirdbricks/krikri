describe "divergence corpus" do
  it "replays 3616-vars-files-context" do
    expected, actual, report = divergence_transcripts(3616, "vars-files-context")
    assert_equal(expected, actual, report)
  end
end
