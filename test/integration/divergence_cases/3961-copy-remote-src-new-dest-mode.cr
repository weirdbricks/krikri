describe "divergence corpus" do
  it "replays 3961-copy-remote-src-new-dest-mode" do
    expected, actual, report = divergence_transcripts(3961, "copy-remote-src-new-dest-mode")
    assert_equal(expected, actual, report)
  end
end
