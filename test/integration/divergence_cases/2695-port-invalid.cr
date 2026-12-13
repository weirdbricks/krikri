describe "divergence corpus" do
  it "replays 2695-port-invalid" do
    expected, actual, report = divergence_transcripts(2695, "port-invalid")
    assert_equal(expected, actual, report)
  end
end
