describe "divergence corpus" do
  it "replays 3577-lookup-block-tag-undefined" do
    expected, actual, report = divergence_transcripts(3577, "lookup-block-tag-undefined")
    assert_equal(expected, actual, report)
  end
end
