describe "divergence corpus" do
  it "replays 3910-template-empty-dest-order" do
    expected, actual, report = divergence_transcripts(3910, "template-empty-dest-order")
    assert_equal(expected, actual, report)
  end
end
