describe "divergence corpus" do
  it "replays 3616-invalid-host-pattern-regex" do
    expected, actual, report = divergence_transcripts(3616, "invalid-host-pattern-regex")
    assert_equal(expected, actual, report)
  end
end
