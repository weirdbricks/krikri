describe "divergence corpus" do
  it "replays 2609-parted-defaults-empties-and-resize" do
    expected, actual, report = divergence_transcripts(2609, "parted-defaults-empties-and-resize")
    assert_equal(expected, actual, report)
  end
end
