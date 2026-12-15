describe "divergence corpus" do
  it "replays 2873-vaulted-file-missing" do
    expected, actual, report = divergence_transcripts(2873, "vaulted-file-missing")
    assert_equal(expected, actual, report)
  end
end
