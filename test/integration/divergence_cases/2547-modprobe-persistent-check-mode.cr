describe "divergence corpus" do
  it "replays 2547-modprobe-persistent-check-mode" do
    expected, actual, report = divergence_transcripts(2547, "modprobe-persistent-check-mode")
    assert_equal(expected, actual, report)
  end
end
