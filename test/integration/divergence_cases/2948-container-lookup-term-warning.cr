describe "divergence corpus" do
  it "replays 2948-container-lookup-term-warning" do
    expected, actual, report = divergence_transcripts(2948, "container-lookup-term-warning")
    assert_equal(expected, actual, report)
  end
end
