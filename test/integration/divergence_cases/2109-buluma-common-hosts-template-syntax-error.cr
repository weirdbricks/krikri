describe "divergence corpus" do
  it "replays 2109-buluma-common-hosts-template-syntax-error" do
    expected, actual, report = divergence_transcripts(2109, "buluma-common-hosts-template-syntax-error")
    assert_equal(expected, actual, report)
  end
end
