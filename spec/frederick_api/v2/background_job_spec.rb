# frozen_string_literal: true

require 'spec_helper'

describe FrederickAPI::V2::BackgroundJob do
  it_behaves_like 'v2_resource'

  describe 'class attributes' do
    describe 'read_only_attributes' do
      let(:base_read_only_attributes) { %i[id type links meta relationships] }

      it 'has right read only attributes' do
        expect(described_class.read_only_attributes).to eq base_read_only_attributes
        expect(described_class.superclass.read_only_attributes).to eq base_read_only_attributes
      end
    end
  end

  describe 'state readers' do
    let(:job) { described_class.new('id' => 'job-1', 'status' => 'error', 'messages' => ['the import failed']) }

    it 'reads the id, status and messages from the attributes' do
      expect(job.id).to eq 'job-1'
      expect(job.status).to eq 'error'
      expect(job.errors).to eq ['the import failed']
    end

    context 'without those attributes' do
      let(:job) { described_class.new }

      it 'returns nil for each' do
        expect(job.id).to be_nil
        expect(job.status).to be_nil
        expect(job.errors).to be_nil
      end
    end
  end

  describe '#has_errors?' do
    it 'is true when the job status is error' do
      expect(described_class.new('status' => 'error')).to have_errors
    end

    it 'is false for any other status' do
      expect(described_class.new('status' => 'processing')).not_to have_errors
    end

    it 'is false without a status' do
      expect(described_class.new).not_to have_errors
    end
  end

  describe '#retry_after' do
    let(:job) { described_class.new }

    def respond_with(retry_after)
      headers = Faraday::Utils::Headers.new
      headers['Retry-After'] = retry_after unless retry_after.nil?
      job.response = { headers: headers, status: 200 }
    end

    it 'is the Retry-After header in seconds' do
      respond_with('42')
      expect(job.retry_after).to eq 42
    end

    it 'is at least one second' do
      respond_with('0')
      expect(job.retry_after).to eq 1
    end

    it 'is one second without the header' do
      respond_with(nil)
      expect(job.retry_after).to eq 1
    end

    it 'keeps the first value it read' do
      respond_with('42')
      job.retry_after
      respond_with('7')
      expect(job.retry_after).to eq 42
    end
  end

  describe '#response_code' do
    let(:job) { described_class.new }

    it 'is the status of the response' do
      job.response = { headers: {}, status: 202 }
      expect(job.response_code).to eq 202
    end

    it 'keeps the first value it read' do
      job.response = { headers: {}, status: 202 }
      job.response_code
      job.response = { headers: {}, status: 303 }
      expect(job.response_code).to eq 202
    end
  end
end
