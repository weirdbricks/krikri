describe "divergence corpus" do
  it "replays 3952-hex-escape-header" do
    expected, actual, report = divergence_transcripts(3952, "hex-escape-header")
    assert_equal(expected, actual, report)
  end
end
