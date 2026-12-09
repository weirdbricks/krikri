describe "divergence corpus" do
  it "replays 2475-cscfi-389ds-lineinfile-kv-origin" do
    expected, actual, report = divergence_transcripts(2475, "cscfi-389ds-lineinfile-kv-origin")
    assert_equal(expected, actual, report)
  end
end
