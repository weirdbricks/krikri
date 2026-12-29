describe "divergence corpus" do
  it "replays 3623-list-wire" do
    expected, actual, report = divergence_transcripts(3623, "list-wire")
    assert_equal(expected, actual, report)
  end
end
