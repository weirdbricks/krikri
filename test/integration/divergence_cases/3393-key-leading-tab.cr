describe "divergence corpus" do
  it "replays 3393-key-leading-tab" do
    expected, actual, report = divergence_transcripts(3393, "key-leading-tab")
    assert_equal(expected, actual, report)
  end
end
