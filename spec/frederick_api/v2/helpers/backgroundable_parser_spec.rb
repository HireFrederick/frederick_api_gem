# frozen_string_literal: true

require 'spec_helper'

describe FrederickAPI::V2::Helpers::BackgroundableParser do
  let(:backgroundable_resource_klass) do
    class FrederickAPI::V2::Background < ::FrederickAPI::V2::Resource
    end
    FrederickAPI::V2::Background
  end
  let(:response) { instance_double(Faraday::Response) }
  let(:result_set) { JsonApiClient::ResultSet.new(result) }

  describe 'superclass' do
    it { expect(described_class.superclass).to eq ::JsonApiClient::Parsers::Parser }
  end

  describe '#parse' do
    before do
      allow(response).to receive_messages(status: status, headers: headers, body: body, env: {})
    end

    context 'when a non-background job response is received' do
      let(:status) { 200 }
      let(:headers) do
        {
          content_type: 'application/vnd.api+json'
        }
      end
      let(:body) do
        {
          'data' => {
            'type' => 'backgrounds',
            'id' => '00000000-0000-0000-0000-000000000000',
            'attributes' => {
              'an_attribute' => 'blahblah'
            },
            'links' => {
              'self' => 'https://api.foo.bar/v2/locations/11111111-1111-1111-1111-111111111111/backgrounds/11111111-1111-1111-1111-111111111111'
            }
          }
        }
      end

      let(:result) { described_class.parse(backgroundable_resource_klass, response) }

      it 'returns a normal response of the correct resource type' do
        expect(result).to be_an_instance_of(JsonApiClient::ResultSet)
        expect(result.length).to eq(1)
        expect(result.first).to be_an_instance_of(FrederickAPI::V2::Background)
      end
    end

    context 'when a non-background job response is received' do
      let(:status) { 200 }
      let(:headers) do
        {
          content_type: 'application/vnd.api+json'
        }
      end
      let(:body) do
        {
          'data' => {
            'type' => 'backgrounds',
            'id' => '00000000-0000-0000-0000-000000000000',
            'attributes' => {
              'an_attribute' => 'blahblah'
            },
            'links' => {
              'self' => 'https://api.foo.bar/v2/locations/11111111-1111-1111-1111-111111111111/backgrounds/11111111-1111-1111-1111-111111111111'
            }
          }
        }
      end

      let(:result) { described_class.parse(backgroundable_resource_klass, response) }

      it 'returns a normal response of the correct resource type' do
        expect(result).to be_an_instance_of(JsonApiClient::ResultSet)
        expect(result.length).to eq(1)
        expect(result.first).to be_an_instance_of(FrederickAPI::V2::Background)
      end
    end

    context 'when a background job response is received' do
      let(:status) { 202 }
      let(:headers) do
        {
          content_type: 'application/vnd.api+json',
          content_location: 'https://api.foo.bar/v2/locations/11111111-1111-1111-1111-111111111111/background_jobs/11111111-1111-1111-1111-111111111111'
        }
      end
      let(:body) do
        {
          'data' => {
            'type' => 'background_jobs',
            'id' => '00000000-0000-0000-0000-000000000000',
            'attributes' => {
              'an_attribute' => 'blahblah'
            },
            'links' => {
              'self' => 'https://api.foo.bar/v2/locations/11111111-1111-1111-1111-111111111111/background_jobs/11111111-1111-1111-1111-111111111111'
            }
          }
        }
      end
      let(:result) { described_class.parse(backgroundable_resource_klass, response) }

      it 'returns a normal response of the correct resource type' do
        expect(result).to be_an_instance_of(JsonApiClient::ResultSet)
        expect(result.length).to eq(1)
        expect(result.first).to be_an_instance_of(FrederickAPI::V2::BackgroundJob)
      end
    end
  end

  describe '.parse, by record type' do
    let(:status) { 202 }
    let(:headers) { { content_type: 'application/vnd.api+json', retry_after: '3' } }
    let(:result) { described_class.parse(backgroundable_resource_klass, response) }

    before do
      allow(response).to receive_messages(status: status, headers: headers, body: body, env: {})
    end

    def record(type, id)
      { 'type' => type, 'id' => id, 'attributes' => {} }
    end

    context 'when the first record is a background job' do
      let(:body) { { 'data' => [record('background_jobs', 'job-1'), record('background_jobs', 'job-2')] } }

      it 'keeps the headers and status of the response on the first job only' do
        expect(result.map(&:class)).to eq [FrederickAPI::V2::BackgroundJob, FrederickAPI::V2::BackgroundJob]
        expect(result.first.response).to eq(headers: headers, status: 202)
        expect(result.last.response).to be_nil
      end
    end

    context 'when only a later record is a background job' do
      let(:body) { { 'data' => [record('backgrounds', 'one'), record('background_jobs', 'job-2')] } }

      it 'parses the records with the requested class' do
        expect(result.map(&:class)).to eq [FrederickAPI::V2::Background, FrederickAPI::V2::Background]
      end
    end

    context 'when there are no records' do
      let(:body) { { 'data' => [] } }

      it 'returns an empty result set' do
        expect(result).to be_an_instance_of(JsonApiClient::ResultSet)
        expect(result).to be_empty
      end
    end
  end
end
