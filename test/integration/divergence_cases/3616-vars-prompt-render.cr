describe "divergence corpus" do
  it "replays 3616-vars-prompt-render" do
    expected, actual, report = divergence_transcripts(3616, "vars-prompt-render")
    assert_equal(expected, actual, report)
  end
end
