describe "divergence corpus" do
  it "replays 3744-template-metadata-shared" do
    expected, actual, report = divergence_transcripts(3744, "template-metadata-shared")
    assert_equal(expected, actual, report)
  end
end
