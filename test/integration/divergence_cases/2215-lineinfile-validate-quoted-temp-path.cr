describe "divergence corpus" do
  it "replays 2215-lineinfile-validate-quoted-temp-path" do
    expected, actual, report = divergence_transcripts(2215, "lineinfile-validate-quoted-temp-path")
    assert_equal(expected, actual, report)
  end
end
