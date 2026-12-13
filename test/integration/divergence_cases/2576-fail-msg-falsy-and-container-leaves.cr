describe "divergence corpus" do
  it "replays 2576-fail-msg-falsy-and-container-leaves" do
    expected, actual, report = divergence_transcripts(2576, "fail-msg-falsy-and-container-leaves")
    assert_equal(expected, actual, report)
  end
end
