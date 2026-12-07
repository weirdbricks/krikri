describe "divergence corpus" do
  it "replays 2430-entercloudsuite-ansible-cfssl" do
    expected, actual, report = divergence_transcripts(2430, "entercloudsuite-ansible-cfssl")
    assert_equal(expected, actual, report)
  end
end
