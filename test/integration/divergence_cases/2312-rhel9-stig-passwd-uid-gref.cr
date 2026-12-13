describe "divergence corpus" do
  it "replays 2312-rhel9-stig-passwd-uid-gref" do
    expected, actual, report = divergence_transcripts(2312, "rhel9-stig-passwd-uid-gref")
    assert_equal(expected, actual, report)
  end
end
