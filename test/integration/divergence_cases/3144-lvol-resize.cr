describe "divergence corpus" do
  it "replays 3144-lvol-resize" do
    expected, actual, report = divergence_transcripts(3144, "lvol-resize")
    assert_equal(expected, actual, report)
  end
end
