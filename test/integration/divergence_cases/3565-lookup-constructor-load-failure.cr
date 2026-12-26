describe "divergence corpus" do
  it "replays 3565-lookup-constructor-load-failure" do
    expected, actual, report = divergence_transcripts(3565, "lookup-constructor-load-failure")
    assert_equal(expected, actual, report)
  end
end
