describe "divergence corpus" do
  it "replays 2251-etc-hosts-deprecation-order" do
    expected, actual, report = divergence_transcripts(2251, "etc-hosts-deprecation-order")
    assert_equal(expected, actual, report)
  end
end
