describe "divergence corpus" do
  it "replays 3575-bare-lookup-undefined-when" do
    expected, actual, report = divergence_transcripts(3575, "bare-lookup-undefined-when")
    assert_equal(expected, actual, report)
  end
end
