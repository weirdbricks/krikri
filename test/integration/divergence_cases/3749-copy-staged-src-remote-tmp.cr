describe "divergence corpus" do
  it "replays 3749-copy-staged-src-remote-tmp" do
    expected, actual, report = divergence_transcripts(3749, "copy-staged-src-remote-tmp")
    assert_equal(expected, actual, report)
  end
end
