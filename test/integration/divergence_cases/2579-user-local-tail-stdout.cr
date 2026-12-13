describe "divergence corpus" do
  it "replays 2579-user-local-tail-stdout" do
    expected, actual, report = divergence_transcripts(2579, "user-local-tail-stdout")
    assert_equal(expected, actual, report)
  end
end
