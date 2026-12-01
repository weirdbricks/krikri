# CPython's SET iteration order, reproduced.
#
# Several ansible-core error messages name one member of a Python set, so
# which member they name is a hash-table artifact rather than anything about
# the playbook: `TaskInclude.preprocess_data` does
#
#     diff = set(ds.keys()).difference(self.VALID_INCLUDE_KEYWORDS)
#     for k in diff:
#         raise AnsibleParserError("'%s' is not a valid attribute for a %s" % ...)
#
# and the same shape appears for LoopControl, RoleMetadata, Block and the
# `Invalid options for <action>: <opts>` refusals. Picking the offending key
# in the playbook's own key order therefore names a DIFFERENT attribute than
# real ansible does whenever a task trips more than one rule at once - the
# andrewrothstein.alpine-glibc-shim `become:` + `become_user:` include line
# (issue #2161) is the everyday case: real ansible reports `become_user`,
# krikri reported the earlier-written `become`.
#
# Ansible does not reproduce its own choice between two runs either: it is
# CPython's string hash (randomized per process unless PYTHONHASHSEED pins
# it) deciding which slot comes first, which is the same reason
# PluginHelpers::AnsibleArgValidation pins one order for its BOOLEANS_REPR
# tail comment. What krikri reproduces here is the order ansible emits under
# PYTHONHASHSEED=0 - the seed the benchmark harness pins (see
# krikri-role-tester's cmd.cr) and the one a divergence corpus case records
# in its env.txt - because a pinned seed is the only ansible behaviour that
# is stable enough to be a parity target at all.
#
# So this is CPython's own algorithm, not an approximation: siphash13 with a
# zeroed hash secret (what PYTHONHASHSEED=0 means), and the set table's
# insertion/resize/probe rules from Objects/setobject.c (set_add_entry,
# set_insert_clean, set_table_resize). Spec expectations are generated from
# CPython 3.13 itself, so a wrong constant here fails loudly instead of
# quietly reordering an error message.
module Krikri
  module PythonSetOrder
    # The member CPython's `set(names).difference(rejected)` yields first,
    # i.e. the one ansible's `for k in diff:` loop raises on. `rejected` must
    # be a subset of `names`; `names` is in the playbook's own key order.
    def self.first_rejected(names : Array(String), rejected : Array(String)) : String
      skip = rejected.to_set
      image = Table.new
      names.each { |name| image.add(name, string_hash(name)) }

      difference = Table.new
      image.entries.each do |(name, hash)|
        difference.add(name, hash) if skip.includes?(name)
      end
      difference.entries.first[0]
    end

    # The full iteration order of `set(names)`.
    def self.iteration_order(names : Array(String)) : Array(String)
      table = Table.new
      names.each { |name| table.add(name, string_hash(name)) }
      table.entries.map(&.[0])
    end

    # CPython's `hash(a_str)` with a zeroed hash secret (PYTHONHASHSEED=0).
    # `-1` is reserved for "uninitialized" and remapped to `-2` by
    # unicode_hash, so that is turned around here in the unsigned domain.
    def self.string_hash(name : String) : UInt64
      return 0_u64 if name.empty?
      hash = siphash13(hash_bytes(name))
      hash == UInt64::MAX ? UInt64::MAX - 1 : hash
    end

    # A str hashes its internal representation, not the UTF-8 envelope: one
    # byte per char for compact ASCII, else 2-byte (UCS2) or 4-byte (UCS4)
    # code units, native-endian. Ansible's attribute names are ASCII, so the
    # wider kinds only matter for a role that writes a non-ASCII key.
    private def self.hash_bytes(name : String) : Bytes
      codepoints = name.codepoints
      width = if codepoints.all?(&.< 0x80)
                1
              elsif codepoints.all?(&.< 0x10000)
                2
              else
                4
              end
      bytes = Bytes.new(codepoints.size * width)
      codepoints.each_with_index do |codepoint, index|
        width.times do |byte|
          bytes[index * width + byte] = ((codepoint >> (8 * byte)) & 0xff).to_u8
        end
      end
      bytes
    end

    # SipHash-1-3, the hash CPython's Py_HASH_ALGORITHM selects, over the
    # buffer above with a zeroed 128-bit key.
    private def self.siphash13(data : Bytes) : UInt64
      v0 = 0x736f6d6570736575_u64
      v1 = 0x646f72616e646f6d_u64
      v2 = 0x6c7967656e657261_u64
      v3 = 0x7465646279746573_u64
      offset = 0

      while data.size - offset >= 8
        word = le_word(data, offset)
        v3 ^= word
        v0, v1, v2, v3 = sip_round(v0, v1, v2, v3)
        v0 ^= word
        offset += 8
      end

      tail = (data.size.to_u64 & 0xff) << 56
      (data.size - offset).times do |byte|
        tail |= data[offset + byte].to_u64 << (8 * byte)
      end
      v3 ^= tail
      v0, v1, v2, v3 = sip_round(v0, v1, v2, v3)
      v0 ^= tail
      v2 ^= 0xff
      3.times { v0, v1, v2, v3 = sip_round(v0, v1, v2, v3) }
      v0 ^ v1 ^ v2 ^ v3
    end

    private def self.le_word(data : Bytes, offset : Int32) : UInt64
      word = 0_u64
      8.times { |byte| word |= data[offset + byte].to_u64 << (8 * byte) }
      word
    end

    private def self.sip_round(v0 : UInt64, v1 : UInt64, v2 : UInt64, v3 : UInt64) : Tuple(UInt64, UInt64, UInt64, UInt64)
      v0 &+= v1
      v1 = v1.rotate_left(13) ^ v0
      v0 = v0.rotate_left(32)
      v2 &+= v3
      v3 = v3.rotate_left(16) ^ v2
      v0 &+= v3
      v3 = v3.rotate_left(21) ^ v0
      v2 &+= v1
      v1 = v1.rotate_left(17) ^ v2
      v2 = v2.rotate_left(32)
      {v0, v1, v2, v3}
    end

    # One CPython set table: open addressing with the perturb probe sequence,
    # growing to four times the element count once the table passes a 3/5
    # load factor. Iteration walks the slots in index order, which is what the
    # error message's key choice falls out of.
    private class Table
      MINSIZE       =      8
      PERTURB_SHIFT =      5
      LINEAR_PROBES =      9
      MAX_LOAD_NUM  =      5
      MAX_LOAD_DEN  =      3
      LARGE_SET     = 50_000

      def initialize
        @slots = Array(Tuple(String, UInt64)?).new(MINSIZE) { nil }
        @fill = 0
        @used = 0
      end

      private def mask : Int32
        @slots.size - 1
      end

      def entries : Array(Tuple(String, UInt64))
        @slots.compact
      end

      def add(name : String, hash : UInt64) : Nil
        insert(name, hash)
        return if @fill * MAX_LOAD_NUM < mask * MAX_LOAD_DEN
        resize(@used > LARGE_SET ? @used * 2 : @used * 4)
      end

      # set_add_entry's and set_insert_clean's shared probe rules: a
      # LINEAR_PROBES+1-slot linear window from the hash's own slot when the
      # table is wide enough to hold it, else just that one slot, and then
      # the perturb sequence. Both of CPython's entry points land on the same
      # slot the same way, they only differ in what they do on a hit.
      private def insert(name : String, hash : UInt64) : Nil
        index = (hash & mask.to_u64).to_i
        perturb = hash
        loop do
          window = index + LINEAR_PROBES <= mask ? (index..index + LINEAR_PROBES) : (index..index)
          window.each do |slot|
            if @slots[slot]?.nil?
              store(slot, name, hash)
              return
            end
          end
          perturb >>= PERTURB_SHIFT
          index = ((index.to_u64 &* 5 &+ 1 &+ perturb) & mask.to_u64).to_i
        end
      end

      private def store(index : Int32, name : String, hash : UInt64) : Nil
        @slots[index] = {name, hash}
        @fill += 1
        @used += 1
      end

      private def resize(minused : Int32) : Nil
        size = MINSIZE
        while size <= minused
          size <<= 1
        end
        old = entries
        @slots = Array(Tuple(String, UInt64)?).new(size) { nil }
        @fill = 0
        @used = 0
        old.each { |(name, hash)| insert(name, hash) }
      end
    end
  end
end
