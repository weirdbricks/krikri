describe "divergence corpus" do
  it "replays 3008-dep-when-list-item-origin" do
    expected, actual, report = divergence_transcripts(3008, "dep-when-list-item-origin")
    assert_equal(expected, actual, report)
  end
end
