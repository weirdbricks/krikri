describe "divergence corpus" do
  it "replays 3683-urlsplit-preprocessing" do
    expected, actual, report = divergence_transcripts(3683, "urlsplit-preprocessing")
    assert_equal(expected, actual, report)
  end
end
