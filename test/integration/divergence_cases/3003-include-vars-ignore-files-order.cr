describe "divergence corpus" do
  it "replays 3003-include-vars-ignore-files-order" do
    expected, actual, report = divergence_transcripts(3003, "include-vars-ignore-files-order")
    assert_equal(expected, actual, report)
  end
end
