describe "divergence corpus" do
  it "replays 3694-relpath-relative-and-empty" do
    expected, actual, report = divergence_transcripts(3694, "relpath-relative-and-empty")
    assert_equal(expected, actual, report)
  end
end
