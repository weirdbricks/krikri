describe "divergence corpus" do
  it "replays 3616-vars-files-dotdot" do
    expected, actual, report = divergence_transcripts(3616, "vars-files-dotdot")
    assert_equal(expected, actual, report)
  end
end
