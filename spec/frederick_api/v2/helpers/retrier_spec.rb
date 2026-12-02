# frozen_string_literal: true

require 'spec_helper'

# Rails and NewRelic belong to the host app, not to this gem, so there is no class to
# verify their doubles against.
# rubocop:disable RSpec/VerifiedDoubles

describe FrederickAPI::V2::Helpers::Retrier do
  let(:dummy_class) do
    Class.new do
      include FrederickAPI::V2::Helpers::Retrier
      def dummy_method; end
    end
  end

  let(:retry_times) { 3 }
  let(:calling_times) { 0 }
  let(:dummy_class_instance) { dummy_class.new }
  let(:test_block) do
    lambda do
      dummy_class_instance.dummy_method
      raise 'Exception: test'
    end
  end

  before { allow(FrederickAPI.config).to receive(:retry_times).and_return(retry_times) }

  describe '#retry_block' do
    before do
      allow(dummy_class_instance).to receive(:dummy_method).and_call_original
      sleeps = 0
      # A retry loop that never ends fails the example instead of hanging the suite.
      allow(dummy_class_instance).to receive(:sleep) { raise 'retried too often' if (sleeps += 1) > 10 }
    end

    it 'expects to raise error after 3 retries' do
      expect { dummy_class_instance.retry_block(retry_times, &test_block) }.to raise_error 'Exception: test'
      expect(dummy_class_instance).to have_received(:dummy_method).exactly(retry_times).times
    end
  end

  describe '#retry_block, attempt by attempt' do
    let(:retrier) { dummy_class.new }
    let(:agent) { double('NewRelic::Agent', record_metric: nil) }
    let(:sleeps) { [] }
    let(:failures) { [] }

    before do
      stub_const('NewRelic::Agent', agent)
      # Stop a retry loop that never ends instead of hanging the suite.
      allow(retrier).to receive(:sleep) do |seconds|
        sleeps << seconds
        raise 'retried too often' if sleeps.size > 5
      end
    end

    def fail_times(count, value)
      lambda do
        failures << :attempt
        raise "failure #{failures.size}" if failures.size <= count

        value
      end
    end

    it 'returns the value of the block once it succeeds, waiting 5 s longer before each retry' do
      expect(retrier.retry_block(3, &fail_times(2, :done))).to eq :done
      expect(sleeps).to eq [5, 10]
    end

    it 'records each attempt in New Relic' do
      retrier.retry_block(3, &fail_times(2, :done))

      expect(agent).to have_received(:record_metric).with('FrolodexPageFetchAttempt', 1).ordered
      expect(agent).to have_received(:record_metric).with('FrolodexPageFetchAttempt', 2).ordered
      expect(agent).to have_received(:record_metric).with('FrolodexPageFetchAttempt', 3).ordered
    end

    it 'raises the last error after max_attempts attempts' do
      expect { retrier.retry_block(2, &fail_times(5, :done)) }.to raise_error(RuntimeError, 'failure 2')
      expect(failures.size).to eq 2
      expect(sleeps).to eq [5]
    end

    it 'does not wait or retry with one attempt' do
      expect { retrier.retry_block(1, &fail_times(5, :done)) }.to raise_error(RuntimeError, 'failure 1')
      expect(sleeps).to be_empty
    end

    it 'does not retry an exception that is not a StandardError' do
      stop = Class.new(Exception) # rubocop:disable Lint/InheritException
      attempts = 0

      expect do
        retrier.retry_block(3) do
          attempts += 1
          raise stop
        end
      end.to raise_error(stop)
      expect(attempts).to eq 1
    end
  end

  describe '#nr_log_attempts' do
    let(:retrier) { dummy_class.new }

    it 'records the attempt number as a New Relic metric' do
      agent = double('NewRelic::Agent', record_metric: :recorded)
      stub_const('NewRelic::Agent', agent)

      retrier.nr_log_attempts(4)

      expect(agent).to have_received(:record_metric).with('FrolodexPageFetchAttempt', 4)
    end

    it 'returns nil when New Relic is not loaded' do
      hide_const('NewRelic')

      expect(retrier.nr_log_attempts(4)).to be_nil
    end

    it 'returns nil when recording fails' do
      stub_const('NewRelic::Agent', double('NewRelic::Agent'))
      allow(NewRelic::Agent).to receive(:record_metric).and_raise('New Relic is down')

      expect(retrier.nr_log_attempts(4)).to be_nil
    end

    it 'lets an exception that is not a StandardError through' do
      stop = Class.new(Exception) # rubocop:disable Lint/InheritException
      stub_const('NewRelic::Agent', double('NewRelic::Agent'))
      allow(NewRelic::Agent).to receive(:record_metric).and_raise(stop)

      expect { retrier.nr_log_attempts(4) }.to raise_error(stop)
    end
  end
end
# rubocop:enable RSpec/VerifiedDoubles
