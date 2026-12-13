describe "divergence corpus" do
  it "replays 2218-scicore-slurm-hostvars-missing-host" do
    expected, actual, report = divergence_transcripts(2218, "scicore-slurm-hostvars-missing-host")
    assert_equal(expected, actual, report)
  end
end
