describe "divergence corpus" do
  it "replays 3095-anchored-argument-spec-option-keys" do
    expected, actual, report = divergence_transcripts(3095, "anchored-argument-spec-option-keys")
    assert_equal(expected, actual, report)
  end
end
