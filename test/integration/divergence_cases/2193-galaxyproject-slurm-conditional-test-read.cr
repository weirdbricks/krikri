describe "divergence corpus" do
  it "replays 2193-galaxyproject-slurm-conditional-test-read" do
    expected, actual, report = divergence_transcripts(2193, "galaxyproject-slurm-conditional-test-read")
    assert_equal(expected, actual, report)
  end
end
