describe "divergence corpus" do
  it "replays 2666-get-url-ftp-refused" do
    expected, actual, report = divergence_transcripts(2666, "get-url-ftp-refused")
    assert_equal(expected, actual, report)
  end
end
