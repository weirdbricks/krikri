describe "divergence corpus" do
  it "replays 3138-dnf-config-manager-full-audit" do
    expected, actual, report = divergence_transcripts(3138, "dnf-config-manager-full-audit")
    assert_equal(expected, actual, report)
  end
end
