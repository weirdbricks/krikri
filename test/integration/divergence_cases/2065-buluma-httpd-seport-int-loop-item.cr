describe "divergence corpus" do
  it "replays 2065-buluma-httpd-seport-int-loop-item" do
    expected, actual, report = divergence_transcripts(2065, "buluma-httpd-seport-int-loop-item")
    assert_equal(expected, actual, report)
  end
end
