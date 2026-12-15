describe "divergence corpus" do
  it "replays 2864-module-compression-failed-hosts" do
    expected, actual, report = divergence_transcripts(2864, "module-compression-failed-hosts")
    assert_equal(expected, actual, report)
  end
end
