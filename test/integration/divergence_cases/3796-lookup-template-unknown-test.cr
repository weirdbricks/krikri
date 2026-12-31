describe "divergence corpus" do
  it "replays 3796-lookup-template-unknown-test" do
    expected, actual, report = divergence_transcripts(3796, "lookup-template-unknown-test")
    assert_equal(expected, actual, report)
  end
end
