describe "divergence corpus" do
  it "replays 2701-copy-remote-src-directory-checksum" do
    expected, actual, report = divergence_transcripts(2701, "copy-remote-src-directory-checksum")
    assert_equal(expected, actual, report)
  end
end
