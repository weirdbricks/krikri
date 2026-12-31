describe "divergence corpus" do
  it "replays 3783-inline-conditional-soft-frame" do
    expected, actual, report = divergence_transcripts(3783, "inline-conditional-soft-frame")
    assert_equal(expected, actual, report)
  end
end
