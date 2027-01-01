describe "divergence corpus" do
  it "replays 3919-bigint-param-crash" do
    expected, actual, report = divergence_transcripts(3919, "bigint-param-crash")
    assert_equal(expected, actual, report)
  end
end
