describe "divergence corpus" do
  it "replays 2344-ezamriy-epel-block-when-delimiters-order" do
    expected, actual, report = divergence_transcripts(2344, "ezamriy-epel-block-when-delimiters-order")
    assert_equal(expected, actual, report)
  end
end
