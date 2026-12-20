describe "divergence corpus" do
  it "replays 3123-get-url-tls-log-on-stdout" do
    expected, actual, report = divergence_transcripts(3123, "get-url-tls-log-on-stdout")
    assert_equal(expected, actual, report)
  end
end
