describe "divergence corpus" do
  it "replays 2360-uchida-nvidia-container-runtime-skipped-loop-item-deprecations" do
    expected, actual, report = divergence_transcripts(2360, "uchida-nvidia-container-runtime-skipped-loop-item-deprecations")
    assert_equal(expected, actual, report)
  end
end
