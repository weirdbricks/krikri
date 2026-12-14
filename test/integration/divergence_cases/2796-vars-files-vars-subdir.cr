describe "divergence corpus" do
  it "replays 2796-vars-files-vars-subdir" do
    expected, actual, report = divergence_transcripts(2796, "vars-files-vars-subdir")
    assert_equal(expected, actual, report)
  end
end
