describe "divergence corpus" do
  it "replays 3642-lazy-list-python-methods" do
    expected, actual, report = divergence_transcripts(3642, "lazy-list-python-methods")
    assert_equal(expected, actual, report)
  end
end
