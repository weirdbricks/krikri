describe "divergence corpus" do
  it "replays 3143-htpasswd-full-audit" do
    expected, actual, report = divergence_transcripts(3143, "htpasswd-full-audit")
    assert_equal(expected, actual, report)
  end
end
