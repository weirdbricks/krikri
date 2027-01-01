describe "divergence corpus" do
  it "replays 3900-urlsplit-repr-quoting" do
    expected, actual, report = divergence_transcripts(3900, "urlsplit-repr-quoting")
    assert_equal(expected, actual, report)
  end
end
