describe "divergence corpus" do
  it "replays 2088-regex-replace-list-repr" do
    expected, actual, report = divergence_transcripts(2088, "regex-replace-list-repr")
    assert_equal(expected, actual, report)
  end
end
