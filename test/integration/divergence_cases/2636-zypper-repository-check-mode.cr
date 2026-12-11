describe "divergence corpus" do
  it "replays 2636-zypper-repository-check-mode" do
    expected, actual, report = divergence_transcripts(2636, "zypper-repository-check-mode")
    assert_equal(expected, actual, report)
  end
end
