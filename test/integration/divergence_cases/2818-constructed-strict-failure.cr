describe "divergence corpus" do
  it "replays 2818-constructed-strict-failure" do
    expected, actual, report = divergence_transcripts(2818, "constructed-strict-failure")
    assert_equal(expected, actual, report)
  end
end
