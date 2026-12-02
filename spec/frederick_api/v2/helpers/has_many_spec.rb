# frozen_string_literal: true

require 'spec_helper'

describe FrederickAPI::V2::Helpers::HasMany do
  let(:shelf) { Class.new(FrederickAPI::V2::Resource) }

  before do
    stub_const('FrederickAPI::V2::Shelf', shelf)
    stub_const('FrederickAPI::V2::Book', Class.new(FrederickAPI::V2::Resource))
  end

  describe '.has_many' do
    it 'adds a has_many association for the name, the resource and the options' do
      shelf.has_many :books, class_name: 'FrederickAPI::V2::Book'

      association = shelf.associations.last
      expect(association).to be_an_instance_of(described_class::Association)
      expect(association.attr_name).to eq :books
      expect(association.klass).to be shelf
      expect(association.options).to eq(class_name: 'FrederickAPI::V2::Book')
    end

    it 'takes no options' do
      shelf.has_many :books

      expect(shelf.associations.last.options).to eq({})
    end

    it 'keeps the associations declared before, and leaves the parent class alone' do
      shelf.has_many :books
      shelf.has_many :readers, class_name: 'FrederickAPI::V2::Book'

      expect(shelf.associations.map(&:attr_name)).to eq %i[books readers]
      expect(FrederickAPI::V2::Resource.associations).to be_empty
    end
  end

  describe described_class::Association do
    let(:url) { 'http://test.host/v2/shelves/1/books' }
    let(:association) { described_class.new(:books, shelf, class_name: 'FrederickAPI::V2::Book') }

    describe '#data' do
      it 'returns a query builder for the associated class that requests the related link' do
        query_builder = association.data(url)

        expect(query_builder).to be_an_instance_of(FrederickAPI::V2::Helpers::QueryBuilder)
        expect(query_builder.klass).to be FrederickAPI::V2::Book
        expect(query_builder.requestor).to be_an_instance_of(FrederickAPI::V2::Helpers::Requestor)
        expect(query_builder.requestor.path).to eq url
      end

      it 'sends the request to the related link when it is loaded' do
        stub_request(:get, url)
          .to_return(headers: { content_type: 'application/vnd.api+json' },
                     body: { data: [{ id: 1, type: 'books', attributes: { title: 'Circuit' } }] }.to_json)

        expect(association.data(url).to_a.map(&:title)).to eq ['Circuit']
      end
    end
  end
end
