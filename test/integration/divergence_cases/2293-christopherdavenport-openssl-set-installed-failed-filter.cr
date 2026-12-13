describe "divergence corpus" do
  it "replays 2293-christopherdavenport-openssl-set-installed-failed-filter" do
    expected, actual, report = divergence_transcripts(2293, "christopherdavenport-openssl-set-installed-failed-filter")
    assert_equal(expected, actual, report)
  end
end
