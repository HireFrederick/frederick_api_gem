# frozen_string_literal: true

require 'spec_helper'

# Rails and NewRelic belong to the host app, not to this gem, so there is no class to
# verify their doubles against.
# rubocop:disable RSpec/VerifiedDoubles

describe FrederickAPI::V2::Helpers::Paginator do
  let(:data) { {} }
  let(:first_result) { FrederickAPI::V2::Resource.new }
  let(:result) { [first_result, 'b'] }
  let(:result_set) { JsonApiClient::ResultSet.new(result) }
  let(:paginator) do
    subj = described_class.new(result_set, data)
    result_set.pages = subj
    subj
  end
  let(:retry_times) { 3 }
  let(:links) { { 'first' => 'first_link' } }
  let(:eligible_page_count_val) { 5 }

  before do
    allow(FrederickAPI.config).to receive(:retry_times).and_return(retry_times)
    sleeps = 0
    # A retry loop that never ends fails the example instead of hanging the suite.
    allow(paginator).to receive(:sleep) { raise 'retried too often' if (sleeps += 1) > 10 }
  end

  describe 'superclass' do
    it { expect(described_class.superclass).to eq JsonApiClient::Paginating::Paginator }
  end

  describe 'class attrs' do
    it 'has right values set for class attrs' do
      expect(described_class.page_param).to eq 'number'
      expect(described_class.per_page_param).to eq 'size'
    end
  end

  describe '#total_pages' do
    before do
      expect(paginator).to receive(:links).and_return links
    end

    context 'no last link' do
      it 'current page' do
        expect(paginator.total_pages).to eq 1
      end
    end
  end

  describe '#per_page' do
    context 'no per page param' do
      it 'returns length of result set' do
        expect(paginator.per_page).to eq 2
      end
    end

    context 'per page param exists' do
      let(:params) { { 'page.size' => '5' } }

      it 'returns per page param' do
        expect(paginator).to receive(:params).and_return params
        expect(paginator.per_page).to eq 5
      end
    end
  end

  describe '#current_page' do
    it 'returns current page number' do
      expect(paginator.current_page).to eq 1
    end
  end

  describe '#all_records' do
    let(:current_page) { 2 }
    let(:total_pages) { 4 }
    let(:result2) { %w[c] }
    let(:result3) { %w[d e] }
    let(:new_result_set) do
      rs = JsonApiClient::ResultSet.new(result2)
      rs.pages = paginator
      rs
    end
    let(:new_result_set2) do
      rs = JsonApiClient::ResultSet.new(result3)
      rs.pages = paginator
      rs
    end

    context 'returns result from all pages' do
      before do
        expect(paginator).to receive(:current_page).with(no_args).and_return(current_page)
        expect(paginator).to receive(:total_pages).with(no_args).and_return(total_pages)
        expect(paginator).to receive(:next).with(no_args).and_return(new_result_set)
        expect(paginator).to receive(:next).with(no_args).and_return(new_result_set2)
      end

      it 'aggregates all the remaining pages' do
        expect(paginator.all_records).to eq(result + result2 + result3)
      end
    end

    context 'returns blank data from pages' do
      before do
        expect(paginator).to receive(:current_page).with(no_args).and_return(current_page)
        expect(paginator).to receive(:total_pages).with(no_args).and_return(total_pages)
        expect(paginator).to receive(:next).exactly(retry_times).times.with(no_args).and_return(nil)
      end

      it 'raise the next link not found' do
        expect { paginator.all_records }.to raise_error 'next link not found'
      end
    end
  end

  describe '#retry_block' do
    let(:current_page) { 1 }
    let(:total_pages) { 2 }

    context '2nd retry returns data' do
      before do
        expect(paginator).to receive(:current_page).with(no_args).and_return(current_page)
        expect(paginator).to receive(:total_pages).with(no_args).and_return(total_pages)
        expect(paginator).to receive(:next).with(no_args).and_return(nil)
        expect(paginator).to receive(:next).with(no_args).and_return(result_set)
      end

      it 'retry 2 times' do
        expect(paginator.all_records).to eq(result + result_set)
      end
    end

    context 'data is not returned after n retry' do
      before do
        expect(paginator).to receive(:current_page).with(no_args).and_return(current_page)
        expect(paginator).to receive(:total_pages).with(no_args).and_return(total_pages)
        expect(paginator).to receive(:next).with(no_args).and_return(nil)
        expect(paginator).to receive(:next).with(no_args).and_return(nil)
        expect(paginator).to receive(:next).with(no_args).and_return(nil)
      end

      it 'retries n times and raises error' do
        expect { paginator.all_records }.to raise_error 'next link not found'
      end
    end
  end

  describe '#first_link' do
    before do
      allow(paginator).to receive(:links).and_return links
    end

    it 'returns the first link' do
      expect(paginator.first_link).to eq('first_link')
    end
  end

  describe '#pages_to_be_fetched' do
    before do
      allow(FrederickAPI.config).to receive(:jsonapi_campaign_check_enabled).and_return(true)
      allow(paginator).to receive_messages(eligible_page_count: eligible_page_count_val, is_campaign_source?: true,
                                           total_pages: 8, current_page: 1)
    end

    it 'returns the min pages count value' do
      expect(paginator.pages_to_be_fetched).to eq(6)
    end
  end

  def build_paginator(uri: 'http://test.host/v2/users?page.number=1', links: {})
    set = JsonApiClient::ResultSet.new([FrederickAPI::V2::User.new])
    set.uri = uri
    set.links = JsonApiClient::Linking::TopLevelLinks.new(FrederickAPI::V2::User, links)
    described_class.new(set, 'links' => links).tap { |built| set.pages = built }
  end

  describe '#all_records, page by page' do
    let(:third_page) { JsonApiClient::ResultSet.new(%w[e]) }
    let(:second_page) do
      JsonApiClient::ResultSet.new(%w[c d]).tap do |set|
        set.pages = instance_double(described_class, next: third_page)
      end
    end
    let(:agent) { double('NewRelic::Agent', record_metric: nil) }

    before do
      stub_const('NewRelic::Agent', agent)
      allow(paginator).to receive_messages(total_pages: 3, current_page: 1, next: second_page)
    end

    it "follows each page's own next link" do
      expect(paginator.all_records).to eq(result + %w[c d e])
    end

    it 'records the number of pages to fetch in New Relic' do
      paginator.all_records

      expect(agent).to have_received(:record_metric).with('FrolodexPageFetchCount', 2)
    end
  end

  describe '#total_pages, from the last link' do
    it 'is the page number of the last link' do
      paginator = build_paginator(links: { 'last' => 'http://test.host/v2/users?page.number=5&page.size=1' })

      expect(paginator.total_pages).to eq 5
    end

    it 'is the current page when the last link has no page number' do
      paginator = build_paginator(uri: 'http://test.host/v2/users?page.number=2',
                                  links: { 'last' => 'http://test.host/v2/users?page.size=1' })

      expect(paginator.total_pages).to eq 2
    end

    it 'is 0 when the page number of the last link is not a number' do
      paginator = build_paginator(links: { 'last' => 'http://test.host/v2/users?page.number=last' })

      expect(paginator.total_pages).to eq 0
    end
  end

  describe 'page numbers that are not numbers' do
    let(:paginator) { build_paginator(uri: 'http://test.host/v2/users?page.number=one&page.size=ten') }

    it 'count as 0' do
      expect(paginator.current_page).to eq 0
      expect(paginator.per_page).to eq 0
    end
  end

  describe '#first_link, without one' do
    it 'is nil' do
      expect(build_paginator(links: {}).first_link).to be_nil
    end
  end

  describe '#is_campaign_source?' do
    let(:logger) { double('Rails.logger', warn: nil) }

    def filters_link(*filters)
      "http://test.host/v2/locations/abc-123/contacts?#{URI.encode_www_form('filter.filters' => filters.to_json)}"
    end

    def campaign_filter(overrides = {})
      { 'operator' => 'has_no_interaction', 'interaction_type' => 'delivered_email', 'source_type' => 'Campaign' }
        .merge(overrides)
    end

    before { stub_const('Rails', double('Rails', logger: logger)) }

    it 'is true when a filter excludes contacts already sent a campaign email' do
      link = filters_link([{ 'operator' => 'eq', 'value' => 'x' }], [campaign_filter])

      expect(build_paginator(links: { 'first' => link }).is_campaign_source?).to be true
    end

    it 'logs the params of the first link' do
      build_paginator(links: { 'first' => filters_link([campaign_filter]) }).is_campaign_source?

      expect(logger).to have_received(:warn).with(a_string_starting_with('First params: ').and(including('filter.filters')))
    end

    [
      { 'operator' => 'has_interaction' },
      { 'interaction_type' => 'opened_email' },
      { 'source_type' => 'Automation' }
    ].each do |override|
      it "is false for a filter with #{override}" do
        link = filters_link([campaign_filter(override)])

        expect(build_paginator(links: { 'first' => link }).is_campaign_source?).to be false
      end
    end

    it 'reads a flat list of filters too' do
      link = "http://test.host/v2/locations/abc-123/contacts?#{URI.encode_www_form('filter.filters' => [campaign_filter].to_json)}"

      expect(build_paginator(links: { 'first' => link }).is_campaign_source?).to be true
    end

    it 'skips filters that lack the operator, interaction type or source type' do
      partial = [{ 'value' => 'x' }, campaign_filter.except('interaction_type'), campaign_filter.except('source_type')]
      link = filters_link(partial, [campaign_filter])

      expect(build_paginator(links: { 'first' => link }).is_campaign_source?).to be true
    end

    it 'is false without filters' do
      link = 'http://test.host/v2/locations/abc-123/contacts?page.number=1'

      expect(build_paginator(links: { 'first' => link }).is_campaign_source?).to be false
    end

    it 'is false when the links cannot give a URL' do
      paginator = build_paginator
      paginator.result_set.links = Object.new

      expect(paginator.is_campaign_source?).to be false
    end
  end

  describe '#eligible_page_count' do
    let(:link) { 'http://test.host/v2/locations/abc-123/contacts?page.number=1' }
    let(:paginator) { build_paginator(links: { 'first' => link }) }
    let(:cache) { double('Rails.cache') }
    let(:agent) { double('NewRelic::Agent', notice_error: nil) }
    let(:sent_today) { 150 }
    let(:batch_size) { 200 }

    before do
      stub_const('Rails', double('Rails', cache: cache))
      stub_const('NewRelic::Agent', agent)
      allow(cache).to receive(:read).with('emails_sent_today_abc-123').and_return(sent_today)
      allow(FrederickAPI.config).to receive_messages(
        emails_per_day_limit_enabled: true, emails_per_day_limit: 2000, frolodex_batch_fetch_size: batch_size
      )
    end

    it "is the number of whole batches left in the location's daily email limit" do
      expect(paginator.eligible_page_count).to eq 9
    end

    context 'when nothing was sent today' do
      let(:sent_today) { nil }
      let(:batch_size) { 1 }

      it 'counts the whole limit' do
        expect(paginator.eligible_page_count).to eq 2000
      end
    end

    context 'without a batch size' do
      let(:batch_size) { nil }

      [[1000, 1], [1001, 0]].each do |sent, pages|
        context "with #{sent} emails sent" do
          let(:sent_today) { sent }

          it "uses batches of 1000 (#{pages} left)" do
            expect(paginator.eligible_page_count).to eq pages
          end
        end
      end
    end

    context 'when the first link names no location' do
      let(:link) { 'http://test.host/v2/locations//contacts?page.number=1' }

      it 'reports the error to New Relic and returns 0' do
        expect(paginator.eligible_page_count).to eq 0
        expect(agent).to have_received(:notice_error).with(instance_of(NoMethodError), first_link: link)
      end
    end

    it 'lets an exception that is not a StandardError through' do
      stop = Class.new(Exception) # rubocop:disable Lint/InheritException
      allow(cache).to receive(:read).and_raise(stop)

      expect { paginator.eligible_page_count }.to raise_error(stop)
    end

    context 'when the limit is off' do
      before do
        allow(FrederickAPI.config).to receive(:emails_per_day_limit_enabled).and_return(false)
        allow(paginator).to receive_messages(total_pages: 8, current_page: 3)
      end

      it 'is the number of pages left' do
        expect(paginator.eligible_page_count).to eq 5
      end
    end
  end

  describe '#pages_to_be_fetched, by case' do
    before do
      allow(paginator).to receive_messages(eligible_page_count: 2, total_pages: 8, current_page: 3)
    end

    it 'is the pages left when the campaign check is on but the source is not a campaign' do
      allow(FrederickAPI.config).to receive(:jsonapi_campaign_check_enabled).and_return(true)
      allow(paginator).to receive(:is_campaign_source?).and_return(false)

      expect(paginator.pages_to_be_fetched).to eq 5
    end

    it 'is the pages left when they are fewer than the eligible pages of a campaign' do
      allow(FrederickAPI.config).to receive(:jsonapi_campaign_check_enabled).and_return(true)
      allow(paginator).to receive_messages(is_campaign_source?: true, eligible_page_count: 9)

      expect(paginator.pages_to_be_fetched).to eq 5
    end

    it 'is the pages left when the campaign check is off' do
      allow(FrederickAPI.config).to receive(:jsonapi_campaign_check_enabled).and_return(false)
      allow(paginator).to receive(:is_campaign_source?).and_return(true)

      expect(paginator.pages_to_be_fetched).to eq 5
    end
  end

  describe '#nr_log_page_count' do
    it 'records the page count as a New Relic metric' do
      agent = double('NewRelic::Agent', record_metric: :recorded)
      stub_const('NewRelic::Agent', agent)

      paginator.nr_log_page_count(3)

      expect(agent).to have_received(:record_metric).with('FrolodexPageFetchCount', 3)
    end

    it 'returns nil when recording fails' do
      stub_const('NewRelic::Agent', double('NewRelic::Agent'))
      allow(NewRelic::Agent).to receive(:record_metric).and_raise('New Relic is down')

      expect(paginator.nr_log_page_count(3)).to be_nil
    end

    it 'lets an exception that is not a StandardError through' do
      stop = Class.new(Exception) # rubocop:disable Lint/InheritException
      stub_const('NewRelic::Agent', double('NewRelic::Agent'))
      allow(NewRelic::Agent).to receive(:record_metric).and_raise(stop)

      expect { paginator.nr_log_page_count(3) }.to raise_error(stop)
    end
  end

  # having uninitialiazed rails constant errors.
  # describe 'eligible_page_count' do
  #   before do
  #     allow(FrederickAPI.config).to receive(:emails_per_day_limit_enabled).and_return(true)
  #     allow(FrederickAPI.config).to receive(:emails_per_day_limit).and_return(2000)
  #     allow(FrederickAPI.config).to receive(:frolodex_batch_fetch_size).and_return(200)
  #     allow(paginator).to receive(:first_link).and_return('location/some_id/contacts')
  #     allow(Rails.cache).to receive(read).with('emails_sent_today_some_id').and_return(100)
  #   end

  #   it 'should return valid page count' do
  #     expect(paginator.eligible_page_count).to eq(9)
  #   end
  # end
end
# rubocop:enable RSpec/VerifiedDoubles
