describe "divergence corpus" do
  it "replays 2696-copy-remote-src-checksum" do
    expected, actual, report = divergence_transcripts(2696, "copy-remote-src-checksum")
    assert_equal(expected, actual, report)
  end
end
