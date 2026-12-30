describe "divergence corpus" do
  it "replays 3686-urlsplit-port-sign-parsing" do
    expected, actual, report = divergence_transcripts(3686, "urlsplit-port-sign-parsing")
    assert_equal(expected, actual, report)
  end
end
