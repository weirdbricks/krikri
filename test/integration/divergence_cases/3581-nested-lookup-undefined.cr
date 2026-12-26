describe "divergence corpus" do
  it "replays 3581-nested-lookup-undefined" do
    expected, actual, report = divergence_transcripts(3581, "nested-lookup-undefined")
    assert_equal(expected, actual, report)
  end
end
