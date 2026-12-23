describe "divergence corpus" do
  it "replays 3240-copy-remote-src-expansion" do
    expected, actual, report = divergence_transcripts(3240, "copy-remote-src-expansion")
    assert_equal(expected, actual, report)
  end
end
