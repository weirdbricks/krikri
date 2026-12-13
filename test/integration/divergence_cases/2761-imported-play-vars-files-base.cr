describe "divergence corpus" do
  it "replays 2761-imported-play-vars-files-base" do
    expected, actual, report = divergence_transcripts(2761, "imported-play-vars-files-base")
    assert_equal(expected, actual, report)
  end
end
