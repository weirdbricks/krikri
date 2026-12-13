require "../minitest_helper"
require "../../src/krikri/python_set_order"

# Every expectation below is literal CPython 3.13 output generated with
# PYTHONHASHSEED=0 (see src/krikri/python_set_order.cr for why krikri
# reproduces that seed), not krikri's own - so a wrong constant in the
# siphash or table code fails here instead of quietly reordering an error
# message.
describe "Krikri::PythonSetOrder" do
  it "hashes strings like CPython does with a zeroed hash secret" do
    Krikri::PythonSetOrder.string_hash("become").must_equal(11774588976932947822_u64)
    Krikri::PythonSetOrder.string_hash("become_user").must_equal(15051844872237988321_u64)
    Krikri::PythonSetOrder.string_hash("").must_equal(0_u64)
    # A non-ASCII key takes CPython's UCS2 path, not the UTF-8 bytes.
    Krikri::PythonSetOrder.string_hash("naïve").must_equal(10877618701379454783_u64)
  end

  it "iterates set(names) in CPython's slot order" do
    Krikri::PythonSetOrder.iteration_order(
      ["become", "become_user"]).must_equal(["become_user", "become"])
    Krikri::PythonSetOrder.iteration_order(["a", "b"]).must_equal(["a", "b"])
    Krikri::PythonSetOrder.iteration_order(["b", "a"]).must_equal(["a", "b"])
    Krikri::PythonSetOrder.iteration_order(
      ["app_1", "app_10", "app_2", "zzz", "yyy", "xxx"]).must_equal(
      ["yyy", "zzz", "xxx", "app_10", "app_1", "app_2"])
  end

  it "names the key set(ds.keys()).difference(allowed) yields first" do
    # The andrewrothstein.alpine-glibc-shim include line (issue #2161):
    # `become:` is written first, but Ansible's set iterates `become_user:`
    # first, so that is the attribute its error names.
    Krikri::PythonSetOrder.first_rejected(
      ["name", "when", "become", "become_user", "include_tasks"],
      ["become", "become_user"]).must_equal("become_user")
    # Writing the keys the other way round changes nothing - the order comes
    # from the key set, not from the playbook.
    Krikri::PythonSetOrder.first_rejected(
      ["name", "become_user", "become", "include_tasks"],
      ["become_user", "become"]).must_equal("become_user")
    Krikri::PythonSetOrder.first_rejected(
      ["name", "become", "become_user", "become_flags", "become_method", "include_tasks"],
      ["become", "become_user", "become_flags", "become_method"]).must_equal("become_user")
    # Past CPython's 3/5 load factor the table grows to 32 slots, which
    # reorders the survivors again.
    Krikri::PythonSetOrder.first_rejected(
      ["name", "when", "tags", "vars", "register", "loop", "become", "become_user",
       "become_flags", "become_method", "become_exe", "notify", "static",
       "environment", "connection", "remote_user", "throttle", "timeout",
       "debugger", "include_tasks"],
      ["become", "become_user", "become_flags", "become_method", "become_exe",
       "notify", "static"]).must_equal("become_exe")
  end
end
