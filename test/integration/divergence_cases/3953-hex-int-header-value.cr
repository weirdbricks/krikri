describe "divergence corpus" do
  it "replays 3953-hex-int-header-value" do
    expected, actual, report = divergence_transcripts(3953, "hex-int-header-value")
    assert_equal(expected, actual, report)
  end
end
