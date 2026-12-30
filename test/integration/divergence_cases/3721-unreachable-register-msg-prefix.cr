describe "divergence corpus" do
  it "replays 3721-unreachable-register-msg-prefix" do
    expected, actual, report = divergence_transcripts(3721, "unreachable-register-msg-prefix")
    assert_equal(expected, actual, report)
  end
end
