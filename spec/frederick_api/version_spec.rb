# frozen_string_literal: true

require 'spec_helper'

describe 'FrederickAPI::VERSION' do
  it 'is a dotted version number' do
    expect(FrederickAPI::VERSION).to match(/\A\d+\.\d+(\.\d+)?\z/)
  end
end
