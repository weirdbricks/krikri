describe "divergence corpus" do
  it "replays 2280-redhatofficial-dev-shm-remount" do
    expected, actual, report = divergence_transcripts(2280, "redhatofficial-dev-shm-remount")
    assert_equal(expected, actual, report)
  end
end
