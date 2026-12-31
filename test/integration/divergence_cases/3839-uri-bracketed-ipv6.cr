describe "divergence corpus" do
  it "replays 3839-uri-bracketed-ipv6" do
    expected, actual, report = divergence_transcripts(3839, "uri-bracketed-ipv6")
    assert_equal(expected, actual, report)
  end
end
