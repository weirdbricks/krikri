describe "divergence corpus" do
  it "replays 3754-remote-tmp-makedirs-mode" do
    expected, actual, report = divergence_transcripts(3754, "remote-tmp-makedirs-mode")
    assert_equal(expected, actual, report)
  end
end
