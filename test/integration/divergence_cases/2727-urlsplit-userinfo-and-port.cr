describe "divergence corpus" do
  it "replays 2727-urlsplit-userinfo-and-port" do
    expected, actual, report = divergence_transcripts(2727, "urlsplit-userinfo-and-port")
    assert_equal(expected, actual, report)
  end
end
