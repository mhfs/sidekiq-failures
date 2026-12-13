module Sidekiq
  class SortedEntry
    alias_method :super_initialize, :initialize

    def initialize(parent, score, item)
      super_initialize(parent, score, item)

      # 0.3.0 compatibility
      @item.merge!(@item["payload"]) if @item["payload"]
    end

    # Removes this exact entry and pushes it back to its queue. Only the
    # caller whose ZREM removed the entry pushes it, so concurrent retries
    # enqueue it once, and other failures with the same score stay put.
    def retry_failure
      removed = Sidekiq.redis { |conn| conn.zrem(Sidekiq::Failures::LIST_KEY, value) }
      # redis-rb returns a boolean for a single member, redis-client an integer
      return [] unless removed == true || removed == 1

      [Sidekiq::Client.push(Sidekiq.load_json(value))]
    end
  end
end
