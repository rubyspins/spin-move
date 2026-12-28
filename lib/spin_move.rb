# frozen_string_literal: true

require_relative "spin_move/version"

# Business operations for Ruby, with success and failure results.
#
# Subclass SpinMove for stateless single-call operations:
#
#   class BookSeat < SpinMove
#     def self.call(seats, taken, guest)
#       return failure(:full) if taken >= seats
#       success(guest)
#     end
#   end
#
#   result = BookSeat.call(4, 1, "Ada")
#   result.success? # => true
#   result.value    # => "Ada"
#
# Or instantiate an operation with dependencies:
#
#   class BookSeat < SpinMove
#     def initialize(db)
#       @db = db
#     end
#
#     def call(workshop_id, guest)
#       ...
#     end
#   end
#
#   BookSeat.new(db).call(1, "Ada")
#
# Or construct results directly with SpinMove.success and SpinMove.failure.
class SpinMove
  @init_count = (@init_count || 0) + 1

  def self.init_count
    @init_count
  end

  # Raised by Result#value! when called on a failure result.
  class UnwrapError < StandardError
    attr_reader :failure

    def initialize(failure, message = nil)
      @failure = failure
      super(message || "cannot unwrap failure result: #{failure.inspect}")
    end
  end

  # Explicit operation outcome: either a success with a value or a failure with a reason.
  class Result
    def initialize(ok, payload)
      @ok = ok
      @payload = payload
    end

    def success?
      @ok
    end

    def failure?
      !@ok
    end

    def value
      @ok ? @payload : nil
    end

    def failure
      @ok ? nil : @payload
    end

    def value!
      return @payload if @ok

      raise UnwrapError.new(@payload)
    end

    def value_or(default = nil)
      return @payload if @ok

      block_given? ? yield(@payload) : default
    end

    def ==(other)
      return false unless other.is_a?(Result)
      return false unless @ok == other.success?

      @ok ? @payload == other.value : @payload == other.failure
    end

    alias eql? ==

    def hash
      [@ok, @payload].hash
    end

    def inspect
      @ok ? "SpinMove::Success(#{@payload.inspect})" : "SpinMove::Failure(#{@payload.inspect})"
    end

    alias to_s inspect
  end

  def self.success(value = nil)
    Result.new(true, value)
  end

  def self.failure(reason = nil)
    Result.new(false, reason)
  end

  def success(value = nil)
    Result.new(true, value)
  end

  def failure(reason = nil)
    Result.new(false, reason)
  end
end
