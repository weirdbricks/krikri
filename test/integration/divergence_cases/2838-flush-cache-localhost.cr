describe "divergence corpus" do
  it "replays 2838-flush-cache-localhost" do
    expected, actual, report = divergence_transcripts(2838, "flush-cache-localhost")
    assert_equal(expected, actual, report)
  end
end
