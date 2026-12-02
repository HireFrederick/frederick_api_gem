# frozen_string_literal: true

require 'spec_helper'

describe FrederickAPI::V2::Helpers::QueryBuilder do
  let(:resource_class) { FrederickAPI::V2::Resource }
  let(:query_builder) { described_class.new(resource_class) }

  describe '#initialize' do
    let(:requestor) { FrederickAPI::V2::Helpers::Requestor.new(resource_class) }
    let(:query_builder) { described_class.new(resource_class, requestor: requestor) }

    it 'accepts optional requestor' do
      expect(query_builder.requestor).to eq requestor
    end

    context 'without a requester' do
      let(:query_builder) { described_class.new(resource_class) }

      it 'uses resource_class default requestor' do
        expect(query_builder.requestor).to eq query_builder.requestor
      end
    end
  end

  describe '#params' do
    let(:result) do
      {
        'filter.name' => 'covfefe',
        'page.number' => 2,
        'page.size' => 30,
        'includes' => 'packages',
        'fields.billing_contacts' => 'title,body',
        sort: 'age'
      }
    end

    before do
      allow(query_builder).to receive_messages(
        filter_params: { filter: { name: 'covfefe' } },
        pagination_params: { page: { number: 2, size: 30 } },
        order_params: { sort: 'age' },
        includes_params: { includes: 'packages' },
        select_params: { fields: { 'billing_contacts' => 'title,body' } }
      )
    end

    it 'returns correct hash' do
      expect(query_builder.params).to eq result
    end
  end

  describe '#filter_params' do
    let(:filter_array) { ['b', 1] }
    let(:filters) { { foo: 'bar', c: true, a: filter_array } }
    let(:query_builder) { FrederickAPI::V2::User.where(filters) }

    it 'transforms arrays into comma delimited strings' do
      expect(query_builder.filter_params).to eq(filter: filters.merge(a: filter_array.join(',')))
    end
  end

  describe '#all_records' do
    let(:result_set) { JsonApiClient::ResultSet.new }
    let(:paginator) { FrederickAPI::V2::Helpers::Paginator.new(result_set, {}) }
    let(:all_records) { 'all_records' }

    after { expect(query_builder.all_records).to eq all_records }

    it 'call right method chain' do
      expect(query_builder).to receive(:all).with(no_args).and_return(result_set).ordered
      expect(result_set).to receive(:pages).with(no_args).and_return(paginator).ordered
      expect(paginator).to receive(:all_records).with(no_args).and_return(all_records).ordered
    end
  end

  describe '#to_dot_params' do
    let(:filter_params) { { filter: { name: 'name' } } }
    let(:sort_params) { { page: { number: 2, size: 30 } } }
    let(:select_params) { { fields: { 'billing_contacts' => 'title,body' } } }

    it 'returns correct serializations' do
      expect(query_builder.to_dot_params(filter_params)).to eq('filter.name' => 'name')
      expect(query_builder.to_dot_params(sort_params)).to eq('page.number' => 2, 'page.size' => 30)
      expect(query_builder.to_dot_params(select_params)).to eq('fields.billing_contacts' => 'title,body')
    end
  end

  describe '#initialize, without a requestor' do
    it "uses the resource class's requestor" do
      requestor = described_class.new(FrederickAPI::V2::User).requestor

      expect(requestor).to be_an_instance_of(FrederickAPI::V2::Helpers::Requestor)
      expect(requestor.path).to be_nil
      expect(requestor.resource_path({})).to eq 'users'
    end
  end

  describe '#params, of a chained query' do
    let(:query) do
      FrederickAPI::V2::Contact
        .where(location_id: 'loc-1', name: 'Circuit')
        .includes(:contact_lists)
        .includes(:interactions)
        .order(:created_at)
        .page(2)
        .per(10)
        .with_params(source: 'circuit')
        .with_params(view: 'full')
    end

    it 'flattens nested params to dots and keeps the order, path and extra params' do
      expect(query.params).to eq(
        'filter.name' => 'Circuit',
        'page.number' => 2,
        'page.size' => 10,
        'include' => 'contact_lists,interactions',
        sort: 'created_at',
        path: { location_id: 'loc-1' },
        source: 'circuit',
        view: 'full'
      )
    end

    it 'adds the primary key' do
      query = described_class.new(FrederickAPI::V2::User, primary_key: 'user-1').where(name: 'Circuit')

      expect(query.params).to include(id: 'user-1', 'filter.name' => 'Circuit')
    end

    it 'leaves the query it was chained from unchanged' do
      base = FrederickAPI::V2::Contact.where(location_id: 'loc-1', name: 'Circuit').page(1).with_params(source: 'a')
      before = base.params.deep_dup

      base.where(location_id: 'loc-2', email: 'circuit-user@gmail.com').page(3).with_params(source: 'b').includes(:x)

      expect(base.params).to eq before
    end
  end

  describe '#filter_params, with an Array subclass value' do
    let(:ids) { Class.new(Array).new(%w[a b]) }

    it 'joins it like an Array' do
      expect(FrederickAPI::V2::User.where(id: ids).filter_params).to eq(filter: { id: 'a,b' })
    end
  end

  describe '#to_dot_params, with a nested HashWithIndifferentAccess' do
    it 'flattens it like a Hash' do
      params = { filter: ActiveSupport::HashWithIndifferentAccess.new(name: 'Circuit') }

      expect(query_builder.to_dot_params(params)).to eq('filter.name' => 'Circuit')
    end

    it 'returns an empty hash for an empty hash' do
      expect(query_builder.to_dot_params({})).to eq({})
    end
  end

  describe 'fetching through a given requestor' do
    let(:url) { 'http://test.host/v2/custom/users' }
    let(:requestor) { FrederickAPI::V2::Helpers::Requestor.new(FrederickAPI::V2::User, url) }

    before do
      stub_request(:get, url).with(query: { 'filter.name' => 'Circuit', 'page.number' => '2' })
        .to_return(headers: { content_type: 'application/vnd.api+json' },
                   body: { data: [{ id: 'u1', type: 'users', attributes: { first_name: 'Circuit' } }] }.to_json)
    end

    it 'keeps the requestor through chained calls and requests its path' do
      users = described_class.new(FrederickAPI::V2::User, requestor: requestor).where(name: 'Circuit').page(2).to_a

      expect(users.map(&:first_name)).to eq ['Circuit']
      expect(a_request(:get, url).with(query: { 'filter.name' => 'Circuit', 'page.number' => '2' })).to have_been_made
    end
  end
end
