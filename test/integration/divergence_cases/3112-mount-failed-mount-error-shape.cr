describe "divergence corpus" do
  it "replays 3112-mount-failed-mount-error-shape" do
    expected, actual, report = divergence_transcripts(3112, "mount-failed-mount-error-shape")
    assert_equal(expected, actual, report)
  end
end
