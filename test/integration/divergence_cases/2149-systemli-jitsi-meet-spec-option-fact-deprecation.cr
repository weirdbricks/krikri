describe "divergence corpus" do
  it "replays 2149-systemli-jitsi-meet-spec-option-fact-deprecation" do
    expected, actual, report = divergence_transcripts(2149, "systemli-jitsi-meet-spec-option-fact-deprecation")
    assert_equal(expected, actual, report)
  end
end
