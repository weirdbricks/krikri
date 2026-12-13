describe "divergence corpus" do
  it "replays 2555-copy-attribute-key-order" do
    expected, actual, report = divergence_transcripts(2555, "copy-attribute-key-order")
    assert_equal(expected, actual, report)
  end
end
