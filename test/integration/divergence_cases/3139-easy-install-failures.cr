describe "divergence corpus" do
  it "replays 3139-easy-install-failures" do
    expected, actual, report = divergence_transcripts(3139, "easy-install-failures")
    assert_equal(expected, actual, report)
  end
end
