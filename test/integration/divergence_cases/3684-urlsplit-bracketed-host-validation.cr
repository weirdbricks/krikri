describe "divergence corpus" do
  it "replays 3684-urlsplit-bracketed-host-validation" do
    expected, actual, report = divergence_transcripts(3684, "urlsplit-bracketed-host-validation")
    assert_equal(expected, actual, report)
  end
end
