describe "divergence corpus" do
  it "replays 2714-constructed-source-sorted-order" do
    expected, actual, report = divergence_transcripts(2714, "constructed-source-sorted-order")
    assert_equal(expected, actual, report)
  end
end
