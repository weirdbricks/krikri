describe "divergence corpus" do
  it "replays 3912-ansible-managed-str" do
    expected, actual, report = divergence_transcripts(3912, "ansible-managed-str")
    assert_equal(expected, actual, report)
  end
end
