describe "divergence corpus" do
  it "replays 3838-uri-leading-space" do
    expected, actual, report = divergence_transcripts(3838, "uri-leading-space")
    assert_equal(expected, actual, report)
  end
end
