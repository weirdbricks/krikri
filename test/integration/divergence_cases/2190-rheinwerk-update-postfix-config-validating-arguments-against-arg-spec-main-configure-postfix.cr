describe "divergence corpus" do
  it "replays 2190-rheinwerk-update-postfix-config-validating-arguments-against-arg-spec-main-configure-postfix" do
    expected, actual, report = divergence_transcripts(2190, "rheinwerk-update-postfix-config-validating-arguments-against-arg-spec-main-configure-postfix")
    assert_equal(expected, actual, report)
  end
end
