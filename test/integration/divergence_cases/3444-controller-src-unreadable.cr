describe "divergence corpus" do
  it "replays 3444-controller-src-unreadable" do
    expected, actual, report = divergence_transcripts(3444, "controller-src-unreadable")
    assert_equal(expected, actual, report)
  end
end
