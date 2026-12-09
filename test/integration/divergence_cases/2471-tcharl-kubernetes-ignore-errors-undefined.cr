describe "divergence corpus" do
  it "replays 2471-tcharl-kubernetes-ignore-errors-undefined" do
    expected, actual, report = divergence_transcripts(2471, "tcharl-kubernetes-ignore-errors-undefined")
    assert_equal(expected, actual, report)
  end
end
