describe "divergence corpus" do
  it "replays 1987-riemann-checksum-failed-when" do
    expected, actual, report = divergence_transcripts(1987, "riemann-checksum-failed-when")
    assert_equal(expected, actual, report)
  end
end
