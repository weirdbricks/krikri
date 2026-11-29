describe "divergence corpus" do
  it "replays 2051-copy-remote-src-takes-source-mode" do
    expected, actual, report = divergence_transcripts(2051, "copy-remote-src-takes-source-mode")
    assert_equal(expected, actual, report)
  end
end
