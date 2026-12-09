describe "divergence corpus" do
  it "replays 2451-pure-ftpd-config-compiled-set-fact" do
    expected, actual, report = divergence_transcripts(2451, "pure-ftpd-config-compiled-set-fact")
    assert_equal(expected, actual, report)
  end
end
