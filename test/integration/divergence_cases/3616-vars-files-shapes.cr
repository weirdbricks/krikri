describe "divergence corpus" do
  it "replays 3616-vars-files-shapes" do
    expected, actual, report = divergence_transcripts(3616, "vars-files-shapes")
    assert_equal(expected, actual, report)
  end
end
