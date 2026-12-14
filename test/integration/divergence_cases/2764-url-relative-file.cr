describe "divergence corpus" do
  it "replays 2764-url-relative-file" do
    expected, actual, report = divergence_transcripts(2764, "url-relative-file")
    assert_equal(expected, actual, report)
  end
end
