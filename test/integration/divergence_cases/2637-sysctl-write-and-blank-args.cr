describe "divergence corpus" do
  it "replays 2637-sysctl-write-and-blank-args" do
    expected, actual, report = divergence_transcripts(2637, "sysctl-write-and-blank-args")
    assert_equal(expected, actual, report)
  end
end
