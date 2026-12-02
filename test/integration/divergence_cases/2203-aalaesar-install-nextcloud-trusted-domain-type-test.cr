describe "divergence corpus" do
  it "replays 2203-aalaesar-install-nextcloud-trusted-domain-type-test" do
    expected, actual, report = divergence_transcripts(2203, "aalaesar-install-nextcloud-trusted-domain-type-test")
    assert_equal(expected, actual, report)
  end
end
