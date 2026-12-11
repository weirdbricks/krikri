describe "divergence corpus" do
  it "replays 2527-ecr-container-build-source-check" do
    expected, actual, report = divergence_transcripts(2527, "ecr-container-build-source-check")
    assert_equal(expected, actual, report)
  end
end
