describe "divergence corpus" do
  it "replays 2326-azavea-python-install-python" do
    expected, actual, report = divergence_transcripts(2326, "azavea-python-install-python")
    assert_equal(expected, actual, report)
  end
end
