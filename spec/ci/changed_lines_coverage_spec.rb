# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require_relative '../../script/changed_lines_coverage'

RSpec.describe ChangedLinesCoverage do
  describe '.parse_diff' do
    it 'lists the added and changed lines per file and skips deletions and removed files' do
      diff = <<~DIFF
        diff --git a/lib/tasks/schedulers.rake b/lib/tasks/schedulers.rake
        --- a/lib/tasks/schedulers.rake
        +++ b/lib/tasks/schedulers.rake
        @@ -45,0 +46,4 @@ namespace :schedulers do
        +  task ping: :environment do
        @@ -10 +14 @@ def x
        +  changed
        @@ -20,2 +23,0 @@ def y
        diff --git a/lib/gone.rb b/lib/gone.rb
        --- a/lib/gone.rb
        +++ /dev/null
        @@ -1,3 +0,0 @@
      DIFF
      expect(described_class.parse_diff(diff)).to eq('lib/tasks/schedulers.rake' => [46, 47, 48, 49, 14])
    end

    it 'decodes the paths Git quotes, so a non-ASCII filename stays in scope' do
      diff = <<~'DIFF'
        diff --git "a/lib/caf\303\251.rb" "b/lib/caf\303\251.rb"
        --- "a/lib/caf\303\251.rb"
        +++ "b/lib/caf\303\251.rb"
        @@ -1,0 +2 @@
        +  x = 1
        diff --git "a/lib/tab\there \"q\".rb" "b/lib/tab\there \"q\".rb"
        +++ "b/lib/tab\there \"q\".rb"
        @@ -0,0 +1 @@
      DIFF
      expect(described_class.parse_diff(diff)).to eq(
        'lib/café.rb' => [2],
        "lib/tab\there \"q\".rb" => [1]
      )
    end

    it 'drops the tab git puts after a name with a space, quoted or not' do
      diff = ['diff --git a/lib/a b.rb b/lib/a b.rb', "+++ b/lib/a b.rb\t", '@@ -0,0 +1 @@',
              'diff --git "a/lib/caf \\303\\251.rb" "b/lib/caf \\303\\251.rb"',
              "+++ \"b/lib/caf \\303\\251.rb\"\t", '@@ -0,0 +2 @@'].join("\n")
      expect(described_class.parse_diff(diff)).to eq('lib/a b.rb' => [1], 'lib/caf é.rb' => [2])
    end

    it 'keeps reading a file when an added line starts with ++ (it shows as +++ inside the hunk)' do
      diff = <<~DIFF
        diff --git a/lib/a.rb b/lib/a.rb
        --- a/lib/a.rb
        +++ b/lib/a.rb
        @@ -1,0 +2,2 @@
        +++ not a header
        +x
        @@ -5,0 +8 @@
        +y
      DIFF
      expect(described_class.parse_diff(diff)).to eq('lib/a.rb' => [2, 3, 8])
    end
  end

  describe '.merge_lines' do
    it 'adds hits and keeps a line not executable when one run never ran it' do
      expect(described_class.merge_lines([nil, 0, 2, nil], [0, 0, 1, nil])).to eq [nil, 0, 3, nil]
      expect(described_class.merge_lines(nil, [1, nil])).to eq [1, nil]
    end
  end

  describe '.load_coverage' do
    it 'merges every run of every resultset file' do
      Dir.mktmpdir do |dir|
        one = File.join(dir, 'one.json')
        two = File.join(dir, 'two.json')
        File.write(one, JSON.generate('unit-0' => { 'coverage' => { '/w/lib/a.rb' => { 'lines' => [1, 0] } } }))
        File.write(two, JSON.generate('integration-0' => { 'coverage' => { '/w/lib/a.rb' => { 'lines' => [0, 4] } } }))
        expect(described_class.load_coverage([one, two])).to eq('/w/lib/a.rb' => [1, 4])
      end
    end
  end

  describe '.assert_measured!' do
    it 'refuses coverage where no line of lib/ ran, as when the suite found no examples' do
      expect { described_class.assert_measured!('/w/lib/a.rb' => [0, nil], '/w/spec/a_spec.rb' => [1]) }
        .to raise_error(ArgumentError, /did the test suite run/)
      expect { described_class.assert_measured!('/w/lib/b.rb' => [nil, 1]) }.not_to raise_error
    end
  end

  describe '.check' do
    let(:source) do
      {
        'lib/tasks/schedulers.rake' => <<~RUBY,
          namespace :schedulers do
            task ping: :environment do
              PingWorker.perform_async
            end
            # :nocov: talks to the real API
            task live: :environment do
              LiveApi.call
            end
            # :nocov:
            # :nocov:
            Unexplained.call
            # :nocov:
          end
        RUBY
        'lib/a.rb' => "class A\nend\n",
        'lib/b.rb' => "# Only runs against the real Mindbody API\n# :nocov:\nRealApi.call\n# :nocov:\n",
        'config/initializers/x.rb' => "X = 1\n",
        'lib/c.rb' => "# :nocov: opened, never closed\nA.call\nB.call\n",
        'lib/d.rb' => "TEXT = <<~T\n  # :nocov: inside a heredoc\nT\ndef x\n  A.call\nend\n# :nocov: a real one\n"
      }
    end
    let(:coverage) do
      { '/home/runner/work/gem/lib/tasks/schedulers.rake' => [1, 1, 0, nil, nil, 1, 0, nil, nil, nil, 0, nil, nil],
        '/home/runner/work/gem/lib/b.rb' => [nil, nil, nil, nil],
        '/home/runner/work/gem/lib/c.rb' => [nil, 0, 0],
        '/home/runner/work/gem/lib/d.rb' => [1, nil, nil, 1, 0, nil, nil] }
    end

    def run_check(changed)
      described_class.check(changed: changed, coverage: coverage, read_source: ->(file) { source.fetch(file) })
    end

    it 'reports a changed line the suite never ran, with its code' do
      result = run_check('lib/tasks/schedulers.rake' => [2, 3, 4])
      expect(result[:uncovered]).to eq('lib/tasks/schedulers.rake' => [[3, '    PingWorker.perform_async']])
      expect(result[:checked]).to eq 2
      expect(described_class.failed?(result)).to be true
    end

    it 'passes when every changed executable line ran' do
      result = run_check('lib/tasks/schedulers.rake' => [1, 2, 4])
      expect(described_class.failed?(result)).to be false
    end

    it 'lists lines inside a :nocov: block with a reason instead of failing on them' do
      result = run_check('lib/tasks/schedulers.rake' => [5, 6, 7, 8, 9])
      expect(described_class.failed?(result)).to be false
      expect(result[:ignored]['lib/tasks/schedulers.rake'])
        .to eq [[5, '  # :nocov: talks to the real API'], [6, '  task live: :environment do'], [7, '    LiveApi.call'],
                [8, '  end'], [9, '  # :nocov:']]
    end

    it 'lists a :nocov: block when the change only adds its markers' do
      result = run_check('lib/tasks/schedulers.rake' => [5, 9])
      expect(described_class.failed?(result)).to be false
      expect(result[:ignored]['lib/tasks/schedulers.rake'])
        .to eq [[5, '  # :nocov: talks to the real API'], [9, '  # :nocov:']]
    end

    it 'accepts the reason in a comment just above the opening marker and shows it' do
      result = run_check('lib/b.rb' => [1, 2, 3, 4])
      expect(described_class.failed?(result)).to be false
      expect(result[:ignored]['lib/b.rb'])
        .to eq [[1, '# Only runs against the real Mindbody API'], [2, '# :nocov:'], [3, 'RealApi.call'],
                [4, '# :nocov:']]
    end

    it 'shows a changed line in a block even when SimpleCov recorded it as nil' do
      result = run_check('lib/b.rb' => [3])
      expect(result[:ignored]['lib/b.rb'])
        .to eq [[1, '# Only runs against the real Mindbody API'], [2, '# :nocov:'], [3, 'RealApi.call']]
    end

    it 'fails a :nocov: block without a reason, whether the change opens it or edits inside it' do
      reasonless = { 'lib/tasks/schedulers.rake' => [[10, '  # :nocov:'], [11, '  Unexplained.call']] }
      expect(run_check('lib/tasks/schedulers.rake' => [10, 11, 12])[:no_reason])
        .to eq('lib/tasks/schedulers.rake' => reasonless['lib/tasks/schedulers.rake'] + [[12, '  # :nocov:']])
      expect(run_check('lib/tasks/schedulers.rake' => [11])[:no_reason]).to eq reasonless
      expect(run_check('lib/tasks/schedulers.rake' => [11])[:uncovered]).to be_empty
    end

    it 'fails the changed lines of a :nocov: block that is never closed instead of excluding the rest of the file' do
      result = run_check('lib/c.rb' => [3])
      expect(described_class.failed?(result)).to be true
      expect(result[:no_reason]).to eq('lib/c.rb' => [[1, '# :nocov: opened, never closed'], [3, 'B.call']])
    end

    it 'does not take `# :nocov:` text inside a heredoc or string for a marker' do
      expect(described_class.failed?(run_check('lib/d.rb' => [4]))).to be false
      expect(run_check('lib/d.rb' => [5])[:uncovered]).to eq('lib/d.rb' => [[5, '  A.call']])
    end

    it 'rejects coverage that does not have one entry per line of the file, as when truncated' do
      coverage['/home/runner/work/gem/lib/b.rb'] = []
      expect { run_check('lib/b.rb' => [3]) }
        .to raise_error(ArgumentError, 'coverage of lib/b.rb has 0 lines, the file has 4: is it from another commit?')
    end

    it 'ignores files outside lib/' do
      result = run_check('config/initializers/x.rb' => [1], 'app/models/x.rb' => [1])
      expect(described_class.failed?(result)).to be false
      expect(result[:checked]).to eq 0
    end

    it 'rejects the coverage as incomplete when a changed in-scope file has no data' do
      expect { run_check('lib/a.rb' => [1], 'lib/tasks/schedulers.rake' => [1]) }
        .to raise_error(ArgumentError, 'coverage has no data for changed file(s): lib/a.rb')
    end
  end

  describe '.ref!' do
    it 'accepts a short or full commit SHA and the fixed refs HEAD and HEAD^1' do
      %w[9f250a6 9f250a645efa10345dd39d2054248fc93d3702df HEAD HEAD^1].each do |ref|
        expect(described_class.ref!(ref)).to eq ref
      end
    end

    it 'refuses anything git could read as an option or another revision expression' do
      ['--output=/tmp/x', '-p', 'main', 'HEAD~1', 'HEAD^2', '9f250a', "HEAD\n", "HEAD\n--output=/tmp/x", '', nil]
        .each do |ref|
          expect { described_class.ref!(ref) }.to raise_error(ArgumentError, /not a commit SHA, HEAD or HEAD\^1/)
        end
    end
  end

  describe '.run' do
    it 'refuses a bad ref before running git' do
      allow(described_class).to receive(:git)
      expect { described_class.run('HEAD^1', '--output=/tmp/x', ['coverage.json']) }.to raise_error(ArgumentError)
      expect(described_class).not_to have_received(:git)
    end

    it 'passes the refs to git and ends with -- before any pathspec' do
      allow(described_class).to receive(:git).and_return("+++ b/lib/a.rb\n@@ -0,0 +1 @@\n", "class A\n")
      allow(described_class).to receive(:load_coverage).and_return('/w/lib/a.rb' => [1])
      described_class.run('HEAD^1', 'HEAD', ['coverage.json'])
      diff_args = ['-U0', '--no-color', '--no-ext-diff', '--src-prefix=a/', '--dst-prefix=b/', '-M',
                   '--diff-filter=d', 'HEAD^1', 'HEAD', '--', 'lib']
      expect(described_class).to have_received(:git).with('diff', *diff_args)
      expect(described_class).to have_received(:git).with('show', 'HEAD:lib/a.rb', '--')
    end
  end

  describe '.main' do
    it 'exits 2 with an error annotation when --base is not an allowed ref' do
      expect { expect(described_class.main(['--base', '--output=/tmp/x', 'coverage.json'])).to eq 2 }
        .to output(/::error title=Changed-lines coverage::ArgumentError: not a commit SHA/).to_stderr
    end
  end

  describe '.report' do
    it 'names each uncovered line with its code' do
      result = { uncovered: { 'lib/tasks/s.rake' => [[3, '  Ping.call'], [4, '  Pong.call']] },
                 no_reason: {}, ignored: {}, checked: 3 }
      text = described_class.report(result)
      expect(text).to include('**2 of 3 changed executable lines are not run by any test.**')
      expect(text).to include("**`lib/tasks/s.rake`** line 3-4\n\n```ruby\n    3    Ping.call\n    4    Pong.call\n```")
      expect(described_class.annotations(result))
        .to eq ['::error file=lib/tasks/s.rake,line=3,endLine=4,title=Not covered by tests::' \
                'Changed lines 3-4 never ran in the test suite']
    end
  end

  describe '.annotations' do
    it 'escapes a file name that holds workflow-command special characters' do
      file = "lib/a,b:c%d\ne.rb"
      result = { uncovered: { file => [[2, 'x']] }, no_reason: { file => [[5, '# :nocov:']] },
                 ignored: {}, checked: 1 }
      expect(described_class.annotations(result).map { |a| a[/\A::error file=([^,]*),/, 1] })
        .to eq ['lib/a%2Cb%3Ac%25d%0Ae.rb'] * 2
    end
  end
end
