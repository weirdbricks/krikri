describe "divergence corpus" do
  it "replays 3588-templated-args-loop-control" do
    expected, actual, report = divergence_transcripts(3588, "templated-args-loop-control")
    assert_equal(expected, actual, report)
  end
end
