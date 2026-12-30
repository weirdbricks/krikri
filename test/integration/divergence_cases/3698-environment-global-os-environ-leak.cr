describe "divergence corpus" do
  it "replays 3698-environment-global-os-environ-leak" do
    expected, actual, report = divergence_transcripts(3698, "environment-global-os-environ-leak")
    assert_equal(expected, actual, report)
  end
end
