describe "divergence corpus" do
  it "replays 2998-steamulo-restic-conditional-origin" do
    expected, actual, report = divergence_transcripts(2998, "steamulo-restic-conditional-origin")
    assert_equal(expected, actual, report)
  end
end
