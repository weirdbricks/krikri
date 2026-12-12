describe "divergence corpus" do
  it "replays 2619-dnf-versionlock-path-lookup" do
    expected, actual, report = divergence_transcripts(2619, "dnf-versionlock-path-lookup")
    assert_equal(expected, actual, report)
  end
end
