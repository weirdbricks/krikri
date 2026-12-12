describe "divergence corpus" do
  it "replays 2623-locale-gen-name-coercion" do
    # locale_gen infers its mechanism from the host's own files before it
    # looks at any name, so the availability failure this case pins only
    # exists once the `locales` package is installed. The replay box has it;
    # a host without it would fail the package check instead and the recorded
    # transcript could never match, so skip rather than report a phantom
    # divergence (see the case's NOTES.md).
    unless File.exists?("/etc/locale.gen") || File.exists?("/var/lib/locales/supported.d")
      skip("needs the host's locale mechanism: the `locales` package is not installed here")
    end
    expected, actual, report = divergence_transcripts(2623, "locale-gen-name-coercion")
    assert_equal(expected, actual, report)
  end
end
