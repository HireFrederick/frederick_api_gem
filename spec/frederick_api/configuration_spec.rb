# frozen_string_literal: true

require 'spec_helper'

module FrederickAPI
  RSpec.describe Configuration do
    let(:example_base_url) { 'https://api.fakefrederick.example.com' }
    let(:example_public_base_url) { 'https://api.public.fakefrederick.example.com' }
    let(:example_api_key) { '1234-4567-1234-5678' }
    let(:example_retry_times) { 3 }
    let(:example_jsonapi_campaign_check_enabled) { 'false' }
    let(:example_emails_per_day_limit) { 2000 }
    let(:example_frolodex_batch_fetch_size) { 2000 }
    let(:example_emails_per_day_limit_enabled) { 'true' }
    let!(:prev_config) { FrederickAPI.config.dup }

    after { FrederickAPI.config = prev_config }

    describe 'FrederickAPI.configure' do
      before do
        FrederickAPI.configure do |c|
          c.base_url = example_base_url
          c.public_base_url = example_public_base_url
          c.api_key = example_api_key
          c.retry_times = example_retry_times
          c.jsonapi_campaign_check_enabled = example_jsonapi_campaign_check_enabled
          c.emails_per_day_limit = example_emails_per_day_limit
          c.frolodex_batch_fetch_size = example_frolodex_batch_fetch_size
          c.emails_per_day_limit_enabled = example_emails_per_day_limit_enabled
        end
      end

      it 'sets @base_url' do
        expect(FrederickAPI.config.base_url).to eq example_base_url
      end

      it 'sets @public_base_url' do
        expect(FrederickAPI.config.public_base_url).to eq example_public_base_url
      end

      it 'sets @api_key' do
        expect(FrederickAPI.config.api_key).to eq '1234-4567-1234-5678'
      end

      it 'sets @retry_times' do
        expect(FrederickAPI.config.retry_times).to eq example_retry_times
      end

      it 'sets @jsonapi_campaign_check_enabled' do
        expect(FrederickAPI.config.jsonapi_campaign_check_enabled).to eq example_jsonapi_campaign_check_enabled
      end

      it 'sets @emails_per_day_limit' do
        expect(FrederickAPI.config.emails_per_day_limit).to eq example_emails_per_day_limit
      end

      it 'sets @frolodex_batch_fetch_size' do
        expect(FrederickAPI.config.frolodex_batch_fetch_size).to eq example_frolodex_batch_fetch_size
      end

      it 'sets @emails_per_day_limit_enabled' do
        expect(FrederickAPI.config.emails_per_day_limit_enabled).to eq example_emails_per_day_limit_enabled
      end
    end
  end

  RSpec.describe Configuration, '::DEFAULTS' do
    let(:variables) do
      %w[FREDERICK_API_BASE_URL FREDERICK_API_PUBLIC_BASE_URL FREDERICK_API_KEY FREDERICK_API_RETRY_TIMES
         JSONAPI_CAMPAIGN_CHECK_ENABLED EMAILS_PER_DAY_LIMIT FROLODEX_BATCH_FETCH_SIZE]
    end

    # DEFAULTS is built once, when the file loads, from the environment of the process.
    before { skip 'a configuration variable is set in this environment' if variables.any? { |name| ENV.key?(name) } }

    it 'points at staging with no API key, one retry and the 1000 limits when no variable is set' do
      expect(described_class::DEFAULTS).to eq(
        base_url: 'https://api.staging.hirefrederick.com',
        public_base_url: 'https://api.public.staging.hirefrederick.com',
        api_key: nil,
        retry_times: 1,
        jsonapi_campaign_check_enabled: false,
        emails_per_day_limit: 1000,
        frolodex_batch_fetch_size: 1000,
        emails_per_day_limit_enabled: false
      )
    end

    it 'is frozen' do
      expect(described_class::DEFAULTS).to be_frozen
    end
  end

  RSpec.describe Configuration, '#initialize' do
    let(:defaults) do
      {
        base_url: 'https://api.circuit.example.com',
        public_base_url: 'https://public.circuit.example.com',
        api_key: 'not-a-real-key',
        retry_times: 7,
        jsonapi_campaign_check_enabled: true,
        emails_per_day_limit: 11,
        frolodex_batch_fetch_size: 13,
        emails_per_day_limit_enabled: true
      }
    end

    before { stub_const('FrederickAPI::Configuration::DEFAULTS', defaults) }

    it 'starts every setting from DEFAULTS' do
      expect(described_class.new).to have_attributes(defaults)
    end

    context 'when the flags are off' do
      let(:defaults) { super().merge(jsonapi_campaign_check_enabled: false, emails_per_day_limit_enabled: false) }

      it 'starts them off' do
        expect(described_class.new).to have_attributes(jsonapi_campaign_check_enabled: false,
                                                       emails_per_day_limit_enabled: false)
      end
    end
  end

  RSpec.describe '.config' do
    let!(:prev_config) { FrederickAPI.config }

    after { FrederickAPI.config = prev_config }

    it 'builds a Configuration on first use and returns the same one afterwards' do
      FrederickAPI.config = nil
      config = FrederickAPI.config
      expect(config).to be_a(Configuration)
      expect(FrederickAPI.config).to be(config)
    end

    it 'keeps a configuration that was set' do
      config = Configuration.new
      FrederickAPI.config = config
      expect(FrederickAPI.config).to be(config)
    end
  end

  RSpec.describe '.configure' do
    it 'yields the current configuration' do
      expect { |block| FrederickAPI.configure(&block) }.to yield_with_args(FrederickAPI.config)
    end
  end
end
