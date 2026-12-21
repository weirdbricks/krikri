describe "divergence corpus" do
  it "replays 3139-easy-install-check-mode" do
    expected, actual, report = divergence_transcripts(3139, "easy-install-check-mode")
    assert_equal(expected, actual, report)
  end
end
