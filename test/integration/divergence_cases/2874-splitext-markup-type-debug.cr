describe "divergence corpus" do
  it "replays 2874-splitext-markup-type-debug" do
    expected, actual, report = divergence_transcripts(2874, "splitext-markup-type-debug")
    assert_equal(expected, actual, report)
  end
end
