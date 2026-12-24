describe "divergence corpus" do
  it "replays 3399-url-lookup-failure" do
    expected, actual, report = divergence_transcripts(3399, "url-lookup-failure")
    assert_equal(expected, actual, report)
  end
end
