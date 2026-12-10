# frozen_string_literal: true

require 'spec_helper'
require 'fileutils'
require 'tmpdir'
require_relative '../../script/changed_lines_coverage'

# Fixture paths are under lib/, which every SCOPE includes, so the spec runs unchanged
# in an application (app/ and lib/) and in a gem (lib/ alone).
RSpec.describe ChangedLinesCoverage, :aggregate_failures do
  describe '.changed_files' do
    it 'reads NUL-delimited name-status, with both paths of a rename' do
      status = "M\0app/models/a b.rb\0R087\0app/old.rb\0app/new.rb\0A\0lib/café.rb\0"
      expect(described_class.changed_files(status))
        .to eq [['app/models/a b.rb', 'app/models/a b.rb'], ['app/old.rb', 'app/new.rb'], %w[lib/café.rb lib/café.rb]]
    end
  end

  describe '.hunk_lines' do
    let(:diff) do
      <<~DIFF
        diff --git a/lib/tasks/schedulers.rake b/lib/tasks/schedulers.rake
        --- a/lib/tasks/schedulers.rake
        +++ b/lib/tasks/schedulers.rake
        @@ -45,0 +46,4 @@ namespace :schedulers do
        +++ b/app/not_a_file.rb
        +@@ -1 +99 @@ not a hunk header either
        @@ -10 +14 @@ def x
        +  changed
        \\ No newline at end of file
        @@ -20,2 +23,0 @@ def y
      DIFF
    end

    it 'reads only the hunk headers, never a hunk line that looks like a file or hunk header' do
      expect(described_class.hunk_lines(diff)).to eq [46, 47, 48, 49, 14]
    end
  end

  describe '.changed_lines' do
    # A real repository, so the names and the diff text come from git itself.
    around do |example|
      Dir.mktmpdir { |dir| Dir.chdir(dir) { example.run } }
    end

    let(:ten) { (1..10).map { |n| "line_#{n} = #{n}\n" }.join }
    let(:before_change) do
      { 'lib/models/a b.rb' => "a = 1\nb = 2\n", 'lib/models/café.rb' => "x = 1\n", 'app/models/a.rb' => "a = 1\n",
        'lib/plus.rb' => "1\n2\n3\n4\n", 'lib/models/old_name.rb' => ten, 'lib/models/gx.rb' => "1\n2\n3\n",
        'lib/models/gone.rb' => "gone = 1\n", 'config/x.rb' => "x = 1\n", 'lib/latin1.rb' => "# caf\xE9\nx = 1\n" }
    end
    let(:after_change) do
      { 'lib/models/a b.rb' => "a = 1\nb = 3\n", 'lib/models/café.rb' => "x = 1\ny = 2\n", 'app/models/a.rb' => "a=2\n",
        'lib/plus.rb' => "1\n++ two\n3\nfour\n", 'lib/models/new_name.rb' => ten.sub('line_5 = 5', 'line_5 = 50'),
        'lib/models/g*.rb' => "g = 1\n", 'lib/models/gx.rb' => "1\n2\nthree\n", 'config/x.rb' => "x = 2\n",
        'lib/latin1.rb' => "# caf\xE9\nx = 2\n" }
    end

    def commit(files, delete: [])
      files.each do |path, text|
        FileUtils.mkdir_p(File.dirname(path))
        File.binwrite(path, text)
      end
      delete.each { |path| File.delete(path) }
      described_class.git('add', '-A', '--', '.')
      described_class.git('-c', 'user.name=spec', '-c', 'user.email=spec@example.com', '-c', 'commit.gpgsign=false',
                          'commit', '-q', '--no-verify', '-m', 'change')
    end

    before do
      described_class.git('init', '-q', '.')
      commit(before_change)
      commit(after_change, delete: ['lib/models/old_name.rb', 'lib/models/gone.rb'])
    end

    it 'lists the changed lines of every changed file in scope, whatever its name' do
      expected = { 'app/models/a.rb' => [1], 'lib/models/a b.rb' => [2], 'lib/models/café.rb' => [2],
                   'lib/plus.rb' => [2, 4], 'lib/models/new_name.rb' => [5], 'lib/models/g*.rb' => [1],
                   'lib/models/gx.rb' => [3], 'lib/latin1.rb' => [2] }
      expect(described_class.changed_lines('HEAD^1', 'HEAD'))
        .to eq(expected.select { |file, _| file.match?(described_class::INCLUDE) })
    end
  end

  describe '.file_diff' do
    it 'diffs a rename pair blob to blob, so a new file at the old path adds none of its lines' do
      allow(described_class).to receive(:git).and_return(+"R090\0app/old.rb\0app/new.rb\0", "@@ -5 +5 @@\n")
      expect(described_class.changed_lines('HEAD^1', 'HEAD')).to eq('app/new.rb' => [5])
      expect(described_class).to have_received(:git)
        .with('diff', '-U0', '--no-color', '--no-ext-diff', 'HEAD^1:app/old.rb', 'HEAD:app/new.rb', '--')
    end
  end

  describe '.merge_lines' do
    it 'adds hits and keeps a line not executable when one run never ran it' do
      expect(described_class.merge_lines([nil, 0, 2, nil], [0, 0, 1, nil])).to eq [nil, 0, 3, nil]
      expect(described_class.merge_lines(nil, [1, nil])).to eq [1, nil]
    end
  end

  describe '.load_coverage' do
    around do |example|
      Dir.mktmpdir { |dir| Dir.chdir(dir) { example.run } }
    end

    def resultset(name, runs)
      File.write(name, runs.to_json)
      name
    end

    let(:repo_files) { ['lib/a.rb', 'lib/b.rb', 'lib/json.rb'] }

    it 'merges every run of every resultset file, keyed by repository path, in either lines format' do
      one = resultset('one.json', 'unit-0' => { 'coverage' => { '/w/lib/a.rb' => { 'lines' => [1, 0] } } })
      two = resultset('two.json', 'integration-0' => { 'coverage' => { '/w/lib/a.rb' => [0, 4] } })
      expect(described_class.load_coverage([one, two], repo_files)).to eq('lib/a.rb' => [1, 4])
    end

    it 'reads a SimpleCov 0.21 resultset with branch coverage and track_files entries' do
      branches = { '[:if, 0, 2, 4, 2, 20]' => { '[:then, 1, 2, 4, 2, 10]' => 1, '[:else, 2, 2, 4, 2, 20]' => 0 } }
      runs = { 'RSpec' => { 'coverage' => { '/w/lib/a.rb' => { 'lines' => [1, 1, nil], 'branches' => branches },
                                            '/w/lib/b.rb' => { 'lines' => [0, nil], 'branches' => {} } },
                            'timestamp' => 1_765_000_000 } }
      expect(described_class.load_coverage([resultset('rs.json', runs)], repo_files))
        .to eq('lib/a.rb' => [1, 1, nil], 'lib/b.rb' => [0, nil])
    end

    it 'refuses a file that is not a SimpleCov resultset' do
      expect { described_class.load_coverage([resultset('list.json', [1])], repo_files) }
        .to raise_error(ArgumentError, /list\.json: not a SimpleCov resultset/)
    end

    it 'refuses two measurements of one file with different line counts' do
      one = resultset('one.json', 'a' => { 'coverage' => { '/w/lib/a.rb' => [1, 0] } })
      two = resultset('two.json', 'b' => { 'coverage' => { '/w/lib/a.rb' => [1, 0, 0] } })
      expect { described_class.load_coverage([one, two], repo_files) }
        .to raise_error(ArgumentError, %r{coverage gives lib/a\.rb both 2 and 3 lines})
    end

    it 'refuses a resultset with no coverage entries, even next to a valid one' do
      valid = resultset('valid.json', 'rspec' => { 'coverage' => { '/w/lib/a.rb' => { 'lines' => [1] } } })
      [{}, { 'cucumber' => { 'coverage' => {} } }].each_with_index do |runs, i|
        expect { described_class.load_coverage([valid, resultset("empty-#{i}.json", runs)], repo_files) }
          .to raise_error(ArgumentError, /empty-#{i}\.json has no coverage entries/)
      end
    end

    it 'refuses a resultset with no executed line of its own, even when another one has hits' do
      rspec = resultset('rspec.json', 'rspec' => { 'coverage' => { '/w/lib/a.rb' => { 'lines' => [1, 0] } } })
      cucumber = resultset('cucumber.json', 'cucumber' => { 'coverage' => { '/w/lib/a.rb' => { 'lines' => [0, 0] } } })
      expect { described_class.load_coverage([rspec, cucumber], repo_files) }
        .to raise_error(ArgumentError, /cucumber\.json: .*did the test suite run/)
    end

    it 'does not count executed dependency lines as the suite running' do
      coverage = { '/w/lib/a.rb' => [0], '/w/lib/b.rb' => [0], '/w/lib/json.rb' => [0], '/opt/ruby/lib/json.rb' => [9] }
      deps = resultset('deps.json', 'rspec' => { 'coverage' => coverage })
      expect { described_class.load_coverage([deps], repo_files) }
        .to raise_error(ArgumentError, /did the test suite run/)
    end
  end

  describe '.repository_coverage' do
    let(:repo_files) { ['lib/models/a.rb', 'lib/b.rb', 'lib/json.rb'] }

    it 'keys the repository files by their path and merges them across checkout roots' do
      coverage = { '/runner-a/repo/lib/models/a.rb' => [0, nil], '/runner-b/repo/lib/models/a.rb' => [1, nil],
                   '/runner-a/repo/lib/b.rb' => [0], '/runner-b/repo/lib/b.rb' => [0] }
      expect(described_class.repository_coverage(coverage, repo_files))
        .to eq('lib/models/a.rb' => [1, nil], 'lib/b.rb' => [0])
    end

    it 'drops dependency files, even one sharing a path with a repository file' do
      coverage = { '/w/lib/models/a.rb' => [0], '/w/lib/b.rb' => [0], '/w/lib/json.rb' => [0],
                   '/opt/ruby/lib/ruby/3.3.0/json.rb' => [5], '/opt/ruby/lib/json.rb' => [5] }
      expect(described_class.repository_coverage(coverage, repo_files))
        .to eq('lib/models/a.rb' => [0], 'lib/b.rb' => [0], 'lib/json.rb' => [0])
    end

    it 'finds the repository path behind a checkout root that itself contains lib/' do
      expect(described_class.repository_coverage({ '/home/runner/lib/w/lib/models/a.rb' => [1] }, repo_files))
        .to eq('lib/models/a.rb' => [1])
    end

    it 'refuses two checkout roots that give one repository file different line counts' do
      coverage = { '/runner-a/repo/lib/b.rb' => [0], '/runner-b/repo/lib/b.rb' => [0, 1] }
      expect { described_class.repository_coverage(coverage, repo_files) }
        .to raise_error(ArgumentError, %r{coverage gives lib/b\.rb both 1 and 2 lines})
    end

    it 'matches a relative key exactly, never as the suffix of another path' do
      expect(described_class.repository_coverage({ 'lib/b.rb' => [0], 'x/lib/b.rb' => [1] }, repo_files))
        .to eq('lib/b.rb' => [0])
    end
  end

  describe '.assert_measured!' do
    it 'refuses coverage where no repository line ran, as when the suite found no examples' do
      expect { described_class.assert_measured!('app/a.rb' => [0, nil], 'lib/b.rb' => nil) }
        .to raise_error(ArgumentError, /did the test suite run/)
      expect { described_class.assert_measured!('lib/b.rb' => [nil, 1]) }.not_to raise_error
    end
  end

  describe '.matching_lines!' do
    it 'refuses coverage that does not have one entry per line of the file, as when truncated' do
      expect { described_class.matching_lines!([], 'lib/b.rb', %w[a b c d]) }
        .to raise_error(ArgumentError, 'coverage of lib/b.rb has 0 lines, the file has 4: is it from another commit?')
      expect(described_class.matching_lines!([1, nil], 'lib/b.rb', %w[a b])).to eq [1, nil]
    end

    it 'accepts coverage that stops at __END__, as Ruby counts it' do
      expect(described_class.matching_lines!([1, nil], 'lib/b.rb', ['a = 1', '__END__', 'data'])).to eq [1, nil]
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
        'lib/b.rb' => "# frozen_string_literal: true\n# lib/b.rb: API client\n# :nocov:\nRealApi.call\n# :nocov:\n",
        'lib/c.rb' => <<~RUBY,
          class C
            def x
              if y
                1
              else
                [
                  2
                ]
              end
            end
          end
        RUBY
        'lib/d.rb' => "# :nocov: only runs against the real Mindbody API\nRealApi.call\n# :nocov:\n",
        'config/initializers/x.rb' => "X = 1\n"
      }
    end
    let(:coverage) do
      { 'lib/tasks/schedulers.rake' => [1, 1, 0, nil, nil, 1, 0, nil, nil, nil, 0, nil, nil],
        'lib/b.rb' => [nil, nil, nil, 0, nil],
        # SimpleCov's stand-in for tracked files no run loaded: 0 for every line
        # but blanks and comments, nil inside a :nocov: block
        'lib/c.rb' => [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
        'lib/d.rb' => [nil, nil, nil] }
    end

    def run_check(changed)
      described_class.check(changed:, coverage:, read_source: ->(file) { source.fetch(file) })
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

    it 'lists every changed line of a :nocov: block with a reason, whatever its hit count, instead of failing' do
      result = run_check('lib/tasks/schedulers.rake' => [5, 6, 7, 8, 9])
      expect(described_class.failed?(result)).to be false
      expect(result[:ignored]['lib/tasks/schedulers.rake'])
        .to eq [[5, '  # :nocov: talks to the real API'], [6, '  task live: :environment do'], [7, '    LiveApi.call'],
                [8, '  end'], [9, '  # :nocov:']]
    end

    it 'takes the reason only from the marker line, never from a comment above it' do
      reasonless = [[3, '# :nocov:'], [4, 'RealApi.call']]
      expect(run_check('lib/b.rb' => [1, 2, 3, 4])[:no_reason]).to eq('lib/b.rb' => reasonless)
      expect(run_check('lib/b.rb' => [4])[:ignored]).to be_empty
    end

    it 'shows a change that only adds :nocov: markers around existing code, with its reason' do
      result = run_check('lib/d.rb' => [1, 3])
      expect(described_class.failed?(result)).to be false
      expect(result[:ignored]['lib/d.rb'])
        .to eq [[1, '# :nocov: only runs against the real Mindbody API'], [3, '# :nocov:']]
      expect(run_check('lib/tasks/schedulers.rake' => [5])[:ignored])
        .to eq('lib/tasks/schedulers.rake' => [[5, '  # :nocov: talks to the real API']])
    end

    it 'lists a reasoned :nocov: block in a file no run loaded, where SimpleCov gives the whole block nil' do
      result = run_check('lib/d.rb' => [2])
      expect(described_class.failed?(result)).to be false
      expect(result[:ignored]['lib/d.rb'])
        .to eq [[1, '# :nocov: only runs against the real Mindbody API'], [2, 'RealApi.call']]
      coverage['lib/tasks/schedulers.rake'] = [0, 0, 0, 0, nil, nil, nil, nil, nil, nil, nil, nil, 0]
      expect(run_check('lib/tasks/schedulers.rake' => [6, 7])[:ignored]['lib/tasks/schedulers.rake'])
        .to eq [[5, '  # :nocov: talks to the real API'], [6, '  task live: :environment do'], [7, '    LiveApi.call']]
    end

    it 'does not count a lone end, else or closing bracket as uncovered in a file no run loaded' do
      expect(run_check('lib/c.rb' => [5, 8, 9, 10, 11])).to include(uncovered: {}, checked: 0)
      coverage['lib/tasks/schedulers.rake'] = [0, 0, 0, 0, nil, nil, nil, nil, nil, nil, nil, nil, 0]
      expect(run_check('lib/tasks/schedulers.rake' => [4, 13])).to include(uncovered: {}, checked: 0)
    end

    it 'still counts the code of a file no run loaded as uncovered' do
      expect(run_check('lib/c.rb' => [3, 4, 5, 6, 7])[:uncovered])
        .to eq('lib/c.rb' => [[3, '    if y'], [4, '      1'], [6, '      [']])
    end

    it 'fails a :nocov: block without a reason, whether the change opens it or edits inside it' do
      reasonless = [[10, '  # :nocov:'], [11, '  Unexplained.call']]
      expect(run_check('lib/tasks/schedulers.rake' => [10, 11, 12])[:no_reason])
        .to eq('lib/tasks/schedulers.rake' => reasonless + [[12, '  # :nocov:']])
      expect(run_check('lib/tasks/schedulers.rake' => [11])[:no_reason])
        .to eq('lib/tasks/schedulers.rake' => reasonless)
      expect(run_check('lib/tasks/schedulers.rake' => [11])[:uncovered]).to be_empty
    end

    it 'does not take marker-like text in a heredoc for a :nocov: marker' do
      source['lib/e.rb'] = "TEXT = <<~DOC\n  # :nocov: not a comment\nDOC\nUncovered.call\n"
      coverage['lib/e.rb'] = [1, nil, nil, 0]
      result = run_check('lib/e.rb' => [1, 2, 3, 4])
      expect(result[:uncovered]).to eq('lib/e.rb' => [[4, 'Uncovered.call']])
      expect(result[:ignored]).to be_empty
    end

    it 'fails a changed file whose last :nocov: marker is never closed, and excludes nothing after it' do
      source['lib/f.rb'] = "X = 1\n# :nocov: talks to the real API\nRealApi.call\nUncovered.call\n"
      coverage['lib/f.rb'] = [1, nil, 0, 0]
      result = run_check('lib/f.rb' => [2, 3, 4])
      expect(result[:uncovered]).to eq('lib/f.rb' => [[3, 'RealApi.call'], [4, 'Uncovered.call']])
      expect(result[:unclosed]).to eq('lib/f.rb' => [[2, '# :nocov: talks to the real API']])
      expect(result[:ignored]).to be_empty
      covered_change = run_check('lib/f.rb' => [1])
      expect(covered_change[:unclosed]).to eq('lib/f.rb' => [[2, '# :nocov: talks to the real API']])
      expect(described_class.failed?(covered_change)).to be true
    end

    it 'reads a source file holding invalid UTF-8 instead of stopping' do
      source['lib/g.rb'] = "# caf\xE9 au lait\nX = 1\n".b
      coverage['lib/g.rb'] = [nil, 0]
      expect(run_check('lib/g.rb' => [1, 2])[:uncovered]).to eq('lib/g.rb' => [[2, 'X = 1']])
    end

    it 'ignores files outside the scope' do
      result = run_check('config/initializers/x.rb' => [1])
      expect(described_class.failed?(result)).to be false
      expect(result[:checked]).to eq 0
    end

    it 'rejects the coverage as incomplete when a changed in-scope file has no data' do
      expect { run_check('lib/a.rb' => [1], 'lib/tasks/schedulers.rake' => [1]) }
        .to raise_error(ArgumentError, 'coverage has no data for changed file(s): lib/a.rb')
    end

    it 'rejects coverage that does not have one entry per line of the changed file' do
      coverage['lib/b.rb'] = []
      expect { run_check('lib/b.rb' => [4]) }
        .to raise_error(ArgumentError, %r{\Acoverage of lib/b\.rb has 0 lines, the file has 5: is it from})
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

    context 'with the refs allowed' do
      before do
        allow(described_class).to receive(:git)
          .and_return(+"lib/a.rb\0", +"M\0lib/a.rb\0", "@@ -0,0 +1 @@\n", "class A\n")
        allow(described_class).to receive(:load_coverage).and_return('lib/a.rb' => [1])
        described_class.run('HEAD^1', 'HEAD', ['coverage.json'])
      end

      let(:scope) { described_class::SCOPE }

      it 'passes the refs to git and ends with -- before any pathspec' do
        names = ['--name-status', '-z', '-M', '--diff-filter=d', 'HEAD^1', 'HEAD', '--', *scope]
        lines = ['-U0', '--no-color', '--no-ext-diff', '-M', 'HEAD^1', 'HEAD', '--', 'lib/a.rb']
        expect(described_class).to have_received(:git).with('--literal-pathspecs', 'diff', *names)
        expect(described_class).to have_received(:git).with('--literal-pathspecs', 'diff', *lines)
        expect(described_class).to have_received(:git).with('show', 'HEAD:lib/a.rb', '--')
      end

      it 'maps coverage to the files in scope at the measured commit' do
        expect(described_class).to have_received(:git).with('ls-tree', '-r', '-z', '--name-only', 'HEAD', '--', *scope)
        expect(described_class).to have_received(:load_coverage).with(['coverage.json'], ['lib/a.rb'])
      end
    end
  end

  describe '.main' do
    # warn is stubbed: Kernel#warn prints nothing when $VERBOSE is nil, as some spec helpers set it.
    it 'exits 2 with an error annotation, before git runs, when --base is not an allowed ref' do
      allow(Open3).to receive(:capture3)
      allow(described_class).to receive(:warn)
      expect(described_class.main(['--base', '--output=/tmp/x', 'coverage.json'])).to eq 2
      expect(described_class).to have_received(:warn)
        .with(/::error title=Changed-lines coverage::ArgumentError: not a commit SHA/)
      expect(Open3).not_to have_received(:capture3)
    end
  end

  describe '.report' do
    it 'names each uncovered line with its code' do
      result = { uncovered: { 'lib/tasks/s.rake' => [[3, '  Ping.call'], [4, '  Pong.call']] },
                 unclosed: {}, no_reason: {}, ignored: {}, checked: 3 }
      text = described_class.report(result)
      expect(text).to include('**2 of 3 changed executable lines are not run by any test.**')
      expect(text).to include("**`lib/tasks/s.rake`** line 3-4\n\n```ruby\n    3    Ping.call\n    4    Pong.call\n```")
      expect(described_class.annotations(result))
        .to eq ['::error file=lib/tasks/s.rake,line=3,endLine=4,title=Not covered by tests::' \
                'Changed lines 3-4 never ran in the test suite']
    end

    it 'percent-encodes a file name in every annotation, so a comma or newline cannot break it' do
      file = "app/a,b:c%\n.rb"
      result = { uncovered: { file => [[1, 'x']] }, unclosed: {}, no_reason: { file => [[5, '# :nocov:'], [6, 'y']] },
                 ignored: {}, checked: 1 }
      expect(described_class.annotations(result).map { |a| a[/\A::error file=([^,]*),/, 1] })
        .to eq ['app/a%2Cb%3Ac%25%0A.rb'] * 2
    end

    it 'asks for a reason on the marker, not a test, when the only failure is a :nocov: block without one' do
      result = { uncovered: {}, unclosed: {}, no_reason: { 'app/a.rb' => [[1, '# :nocov:'], [2, 'x']] }, ignored: {},
                 checked: 0 }
      text = described_class.report(result)
      expect(text).to include('**A changed line is in a `# :nocov:` block without a reason.**')
      expect(text).to include('`# :nocov: <why no test can run this>`')
      expect(text).not_to include('not run by any test')
    end

    it 'names the file and asks for a closing marker when a :nocov: block is never closed' do
      result = { uncovered: {}, unclosed: { 'app/a.rb' => [[2, '# :nocov: real API']] }, no_reason: {}, ignored: {},
                 checked: 1 }
      expect(described_class.report(result))
        .to include('without a closing marker', "**`app/a.rb`** line 2\n\n```ruby\n    2  # :nocov: real API\n```")
      expect(described_class.annotations(result))
        .to eq ['::error file=app/a.rb,line=2,title=nocov block never closed::' \
                'Add a closing # :nocov: marker where the block ends']
    end
  end
end
