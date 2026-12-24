describe "divergence corpus" do
  it "replays 3355-get-url-whitespace-checksum" do
    expected, actual, report = divergence_transcripts(3355, "get-url-whitespace-checksum")
    assert_equal(expected, actual, report)
  end
end
