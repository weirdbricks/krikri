describe "divergence corpus" do
  it "replays 2657-pause-bypass-host-loop" do
    expected, actual, report = divergence_transcripts(2657, "pause-bypass-host-loop")
    assert_equal(expected, actual, report)
  end
end
