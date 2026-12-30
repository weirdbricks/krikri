describe "divergence corpus" do
  it "replays 3771-ignore-unreachable-register-preupload" do
    expected, actual, report = divergence_transcripts(3771, "ignore-unreachable-register-preupload")
    assert_equal(expected, actual, report)
  end
end
