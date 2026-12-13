describe "divergence corpus" do
  it "replays 1988-jtyr-rpmbuild-encode-ini-unknown-filter" do
    expected, actual, report = divergence_transcripts(1988, "jtyr-rpmbuild-encode-ini-unknown-filter")
    assert_equal(expected, actual, report)
  end
end
