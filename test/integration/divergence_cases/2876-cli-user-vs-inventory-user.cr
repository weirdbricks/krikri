describe "divergence corpus" do
  it "replays 2876-cli-user-vs-inventory-user" do
    expected, actual, report = divergence_transcripts(2876, "cli-user-vs-inventory-user")
    assert_equal(expected, actual, report)
  end
end
