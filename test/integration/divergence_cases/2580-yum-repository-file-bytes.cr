describe "divergence corpus" do
  it "replays 2580-yum-repository-file-bytes" do
    expected, actual, report = divergence_transcripts(2580, "yum-repository-file-bytes")
    assert_equal(expected, actual, report)
  end
end
