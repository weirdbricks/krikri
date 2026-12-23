describe "divergence corpus" do
  it "replays 3265-authorized-key-empty-exclusive" do
    expected, actual, report = divergence_transcripts(3265, "authorized-key-empty-exclusive")
    assert_equal(expected, actual, report)
  end
end
