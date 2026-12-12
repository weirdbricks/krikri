describe "divergence corpus" do
  it "replays 2572-runtime-policy-and-kernel" do
    expected, actual, report = divergence_transcripts(2572, "runtime-policy-and-kernel")
    assert_equal(expected, actual, report)
  end
end
