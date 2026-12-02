describe "divergence corpus" do
  it "replays 2220-rhel7-cis-multiline-name-template-origin" do
    expected, actual, report = divergence_transcripts(2220, "rhel7-cis-multiline-name-template-origin")
    assert_equal(expected, actual, report)
  end
end
