describe "divergence corpus" do
  it "replays 3136-dconf-values-and-failures" do
    expected, actual, report = divergence_transcripts(3136, "dconf-values-and-failures")
    assert_equal(expected, actual, report)
  end
end
