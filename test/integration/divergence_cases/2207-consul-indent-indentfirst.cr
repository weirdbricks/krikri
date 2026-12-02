describe "divergence corpus" do
  it "replays 2207-consul-indent-indentfirst" do
    expected, actual, report = divergence_transcripts(2207, "consul-indent-indentfirst")
    assert_equal(expected, actual, report)
  end
end
