describe "divergence corpus" do
  it "replays 2368-postfix-os-nested-default" do
    expected, actual, report = divergence_transcripts(2368, "postfix-os-nested-default")
    assert_equal(expected, actual, report)
  end
end
