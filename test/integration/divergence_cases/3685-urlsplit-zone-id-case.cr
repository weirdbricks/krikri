describe "divergence corpus" do
  it "replays 3685-urlsplit-zone-id-case" do
    expected, actual, report = divergence_transcripts(3685, "urlsplit-zone-id-case")
    assert_equal(expected, actual, report)
  end
end
