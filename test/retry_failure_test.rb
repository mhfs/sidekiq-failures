require "test_helper"
require "sidekiq/web"

# Makes threads take turns at sending Redis commands, one command each, in
# thread order: the most interleaved schedule two simultaneous clicks can get.
class Lockstep
  def initialize(parties)
    @parties = parties
    @turn = 0
    @finished = []
    @mutex = Mutex.new
    @changed = ConditionVariable.new
  end

  def take(index)
    @mutex.synchronize do
      @changed.wait(@mutex, 1) until @turn == index
      begin
        yield
      ensure
        advance
      end
    end
  end

  def finish(index)
    @mutex.synchronize do
      @finished << index
      advance if @turn == index
    end
  end

  private

  def advance
    return if @finished.size == @parties

    loop do
      @turn = (@turn + 1) % @parties
      break unless @finished.include?(@turn)
    end
    @changed.broadcast
  end
end

class LockstepConnection
  def initialize(conn, lockstep)
    @conn = conn
    @lockstep = lockstep
  end

  def method_missing(name, *args, &block)
    index = Thread.current[:lockstep_index]
    return @conn.public_send(name, *args, &block) unless index

    @lockstep.take(index) { @conn.public_send(name, *args, &block) }
  end
  ruby2_keywords(:method_missing) if respond_to?(:ruby2_keywords, true)

  def respond_to_missing?(_name, _include_private = false)
    true
  end
end

module Sidekiq
  describe "Retrying failures" do
    include Rack::Test::Methods

    def app
      Sidekiq::Web
    end

    before do
      @token = SecureRandom.base64(defined?(Sidekiq::Web::TOKEN_LENGTH) ? Sidekiq::Web::TOKEN_LENGTH : 32)
      env 'rack.session', { csrf: @token }
      env 'HTTP_X_CSRF_TOKEN', @token
      # Sidekiq 8.1+ rejects form posts that a browser did not send from the same origin.
      env 'HTTP_SEC_FETCH_SITE', 'same-origin'
      Sidekiq.redis(&:flushdb)
    end

    describe 'when two failures were recorded in the same second' do
      before do
        @first = add_failure(1_700_000_000.25, 'firstjid')
        add_failure(1_700_000_000.75, 'secondjid')
      end

      it 'Retry Now re-enqueues the selected failure and keeps the other' do
        post "/failures/#{@first}", { authenticity_token: @token, retry: 'Retry Now' }

        _(enqueued_jids).must_equal ['firstjid']
        _(failure_jids).must_equal ['secondjid']
      end
    end

    describe 'when two failures share a score' do
      before do
        @first = add_failure(1_700_000_000.0, 'firstjid')
        add_failure(1_700_000_000.0, 'secondjid')
      end

      it 'Retry Now on the failure page re-enqueues only the selected failure' do
        post "/failures/#{@first}", { authenticity_token: @token, retry: 'Retry Now' }

        _(enqueued_jids).must_equal ['firstjid']
        _(failure_jids).must_equal ['secondjid']
      end

      it 'Retry Now on the list re-enqueues only the selected failure' do
        post '/failures', { authenticity_token: @token, key: [@first], retry: 'Retry Now' }

        _(enqueued_jids).must_equal ['firstjid']
        _(failure_jids).must_equal ['secondjid']
      end

      it 'Delete removes only the selected failure' do
        post "/failures/#{@first}", { authenticity_token: @token, delete: 'Delete' }

        _(enqueued_jids).must_equal []
        _(failure_jids).must_equal ['secondjid']
      end
    end

    it 'Retry All re-enqueues every failure once' do
      add_failure(1_700_000_000.25, 'firstjid')
      add_failure(1_700_000_000.75, 'secondjid')
      add_failure(1_700_000_000.75, 'thirdjid')

      post '/failures/all/retry', { authenticity_token: @token }

      _(enqueued_jids.sort).must_equal ['firstjid', 'secondjid', 'thirdjid']
      _(failure_jids).must_equal []
    end

    it 're-enqueues a failure once when two retries of it run at the same time' do
      add_failure(1_700_000_000.0, 'retriedjid')
      entries = Array.new(2) { Failures::FailureSet.new.fetch(1_700_000_000.0, 'retriedjid').first }

      in_lockstep(entries, &:retry_failure)

      _(enqueued_jids).must_equal ['retriedjid']
      _(failure_jids).must_equal []
    end

    def add_failure(score, jid)
      payload = {
        'queue' => 'default',
        'class' => 'HardWorker',
        'args' => ['bob', 5],
        'jid' => jid,
        'enqueued_at' => score - 1000,
        'failed_at' => score,
        'error_class' => 'ArgumentError',
        'error_message' => 'Some new message'
      }
      Sidekiq.redis { |conn| conn.zadd(Failures::LIST_KEY, score, Sidekiq.dump_json(payload)) }

      "#{score}-#{jid}"
    end

    def enqueued_jids
      Sidekiq::Queue.new('default').map(&:jid)
    end

    def failure_jids
      Failures::FailureSet.new.map(&:jid)
    end

    def in_lockstep(items, &block)
      lockstep = Lockstep.new(items.size)
      redis = Sidekiq.method(:redis)
      lockstep_redis = lambda do |&conn_block|
        redis.call { |conn| conn_block.call(LockstepConnection.new(conn, lockstep)) }
      end

      Sidekiq.stub(:redis, lockstep_redis) do
        threads = items.each_with_index.map do |item, index|
          Thread.new do
            Thread.current[:lockstep_index] = index
            begin
              block.call(item)
            ensure
              lockstep.finish(index)
            end
          end
        end
        threads.each(&:join)
      end
    end
  end
end
