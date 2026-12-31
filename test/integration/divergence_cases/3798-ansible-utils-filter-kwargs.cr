describe "divergence corpus" do
  it "replays 3798-ansible-utils-filter-kwargs" do
    expected, actual, report = divergence_transcripts(3798, "ansible-utils-filter-kwargs")
    assert_equal(expected, actual, report)
  end
end
