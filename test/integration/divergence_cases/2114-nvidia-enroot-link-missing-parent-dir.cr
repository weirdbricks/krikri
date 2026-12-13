describe "divergence corpus" do
  it "replays 2114-nvidia-enroot-link-missing-parent-dir" do
    expected, actual, report = divergence_transcripts(2114, "nvidia-enroot-link-missing-parent-dir")
    assert_equal(expected, actual, report)
  end
end
