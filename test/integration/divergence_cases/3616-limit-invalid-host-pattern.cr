describe "divergence corpus" do
  it "replays 3616-limit-invalid-host-pattern" do
    expected, actual, report = divergence_transcripts(3616, "limit-invalid-host-pattern")
    assert_equal(expected, actual, report)
  end
end
