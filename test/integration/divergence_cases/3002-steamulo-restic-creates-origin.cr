describe "divergence corpus" do
  it "replays 3002-steamulo-restic-creates-origin" do
    expected, actual, report = divergence_transcripts(3002, "steamulo-restic-creates-origin")
    assert_equal(expected, actual, report)
  end
end
