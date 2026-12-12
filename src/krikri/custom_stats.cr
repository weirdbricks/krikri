require "json"
require "./py_dump"

module Krikri
  # Backing store for ansible.builtin.set_stats: - ansible's
  # AggregateStats.custom, a single process-wide accumulator (class-level,
  # not per-TaskExecutor-instance) since krikri-playbook.cr constructs a
  # fresh TaskExecutor per play but the custom-stats block Ansible prints
  # is for the WHOLE run, after every play's PLAY RECAP.
  #
  # Ansible keys the accumulator by host name for `per_host: true` and by
  # the literal `_run` otherwise (AggregateStats' `host=None` default),
  # which is also why the callback prints that bucket last, under a
  # `RUN:` label.
  module CustomStats
    @@global = Hash(String, JSON::Any).new
    @@per_host = Hash(String, Hash(String, JSON::Any)).new

    def self.set(key : String, value : JSON::Any, aggregate : Bool, host_name : String?, per_host : Bool) : Nil
      bucket = if per_host && host_name
                 @@per_host[host_name] ||= Hash(String, JSON::Any).new
               else
                 @@global
               end
      if aggregate
        merge_into(bucket, key, value)
      else
        # aggregate: false goes through set_custom_stats, which assigns
        # unconditionally - even over a value of another type.
        bucket[key] = value
      end
    end

    def self.any? : Bool
      !@@global.empty? || !@@per_host.empty?
    end

    def self.empty? : Bool
      @@global.empty? && @@per_host.empty?
    end

    def self.global : Hash(String, JSON::Any)
      @@global
    end

    def self.per_host_data : Hash(String, Hash(String, JSON::Any))
      @@per_host
    end

    # One bucket as the callback prints it: `_dump_results` is json.dumps
    # with indent=1 and sort_keys, its newlines stripped so the bucket is
    # one line, and non-ASCII written through (ensure_ascii=False).
    def self.dump(bucket : Hash(String, JSON::Any)) : String
      Krikri::PyDump.json(JSON::Any.new(bucket), indent: 1, sort_keys: true, ensure_ascii: false)
        .gsub("\n", "")
    end

    # ansible's AggregateStats.update_custom_stats: `+=` over the stored
    # value, but ONLY when the new value's type is an instance of the old
    # one's; a mismatched pair is silently dropped and the earlier value
    # stays (this is what keeps the FIRST of two differently-typed
    # set_stats values for a key, not the last).
    private def self.merge_into(bucket : Hash(String, JSON::Any), key : String, value : JSON::Any) : Nil
      existing = bucket[key]?
      unless existing
        bucket[key] = value
        return
      end
      if merged = aggregate_value(existing, value)
        bucket[key] = merged
      end
    end

    # The `+=` result, or nil for the type combinations ansible drops.
    # isinstance() must hold, and int/float are separate types there. A
    # bool IS an int, but a YAML int arrives as an int SUBCLASS, which a
    # bool does not satisfy - so int+bool keeps the int in either order
    # and only bool+bool sums. That sum is a plain int (True+True is 2),
    # which a later bool fails the same check against.
    private def self.aggregate_value(existing : JSON::Any, value : JSON::Any) : JSON::Any?
      old = existing.raw
      return aggregate_hash(existing, value) if old.is_a?(Hash)
      return aggregate_array(existing, value) if old.is_a?(Array)
      return aggregate_string(existing, value) if old.is_a?(String)
      return aggregate_bool(existing, value) if old.is_a?(Bool)
      return aggregate_int(existing, value) if old.is_a?(Int64)
      return aggregate_float(existing, value) if old.is_a?(Float64)
      nil
    end

    private def self.aggregate_hash(existing : JSON::Any, value : JSON::Any) : JSON::Any?
      return nil unless value.raw.is_a?(Hash)
      JSON::Any.new(merge_hash(existing.as_h, value.as_h))
    end

    private def self.aggregate_array(existing : JSON::Any, value : JSON::Any) : JSON::Any?
      return nil unless value.raw.is_a?(Array)
      JSON::Any.new(existing.as_a + value.as_a)
    end

    private def self.aggregate_string(existing : JSON::Any, value : JSON::Any) : JSON::Any?
      return nil unless value.raw.is_a?(String)
      # A BIGINT_SENTINEL_PREFIX string is an integer to Python, not a
      # value `+` would concatenate.
      return nil if Krikri.bigint_digits(existing.as_s) || Krikri.bigint_digits(value.as_s)
      JSON::Any.new(existing.as_s + value.as_s)
    end

    private def self.aggregate_bool(existing : JSON::Any, value : JSON::Any) : JSON::Any?
      return nil unless value.raw.is_a?(Bool)
      JSON::Any.new((existing.as_bool ? 1_i64 : 0_i64) + (value.as_bool ? 1_i64 : 0_i64))
    end

    private def self.aggregate_int(existing : JSON::Any, value : JSON::Any) : JSON::Any?
      return nil unless value.raw.is_a?(Int64)
      JSON::Any.new(existing.as_i64 + value.as_i64)
    end

    private def self.aggregate_float(existing : JSON::Any, value : JSON::Any) : JSON::Any?
      return nil unless value.raw.is_a?(Float64)
      JSON::Any.new(existing.as_f + value.as_f)
    end

    # ansible.utils.vars.merge_hash: recursive, the newer mapping winning
    # at the leaves, lists and every other value replaced rather than
    # appended.
    private def self.merge_hash(x : Hash(String, JSON::Any), y : Hash(String, JSON::Any)) : Hash(String, JSON::Any)
      return y.dup if x.empty? || x == y
      return x if y.empty?

      merged = x.dup
      y.each do |key, y_value|
        existing = merged[key]?
        merged[key] = if existing.nil?
                        y_value
                      elsif existing.raw.is_a?(Hash) && y_value.raw.is_a?(Hash)
                        JSON::Any.new(merge_hash(existing.as_h, y_value.as_h))
                      else
                        y_value
                      end
      end
      merged
    end
  end
end
