require "krikri-jinja/krikri_jinja"

module KrikriJinja
  def self.values_equal(a : AnyValue, b : AnyValue) : Bool
    if result = container_values_equal(a.raw, b.raw)
      return result
    end
    previous_def
  end

  private def self.container_values_equal(x : AnyV, y : AnyV) : Bool?
    case x
    when Array
      y.is_a?(Array) ? array_item_values_equal(x, y) : nil
    when Hash
      y.is_a?(Hash) ? hash_entry_values_equal(x, y) : nil
    when TupleValue
      y.is_a?(TupleValue) ? tuple_item_values_equal(x, y) : nil
    else
      return nil
    end
  end

  private def self.array_item_values_equal(x : Array(AnyValue), y : Array(AnyValue)) : Bool
    return false unless x.size == y.size
    x.zip(y).all? { |left, right| left.same?(right) || values_equal(left, right) }
  end

  private def self.hash_entry_values_equal(x : Hash(String, AnyValue), y : Hash(String, AnyValue)) : Bool
    return false unless x.size == y.size
    x.all? do |key, value|
      other = y[key]?
      !other.nil? && (value.same?(other) || values_equal(value, other))
    end
  end

  private def self.tuple_item_values_equal(x : TupleValue, y : TupleValue) : Bool
    return false unless x.items.size == y.items.size
    x.items.zip(y.items).all? { |left, right| left.same?(right) || values_equal(left, right) }
  end
end
