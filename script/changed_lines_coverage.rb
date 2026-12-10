# frozen_string_literal: true

# Changed-lines coverage: fails when a line a pull request adds or changes in
# Ruby code is never executed by the test suite.
#
# Usage:
#   ruby script/changed_lines_coverage.rb [--base REF] [--head REF] RESULTSET...
#
#   RESULTSET  one or more SimpleCov .resultset.json files (one per shard or per
#              suite is fine; they are merged the way SimpleCov merges them, after
#              each one is checked on its own)
#   --base     what the change is compared with (default HEAD^1: on a pull_request
#              run HEAD is the merge commit and its first parent is the target branch)
#   --head     the code that was measured (default HEAD)
#   Both refs must be a commit SHA, HEAD or HEAD^1; anything else is refused.
#
# Counts .rb and .rake files under the SCOPE directories (app/ and lib/; a gem
# sets lib/ alone). A line counts as covered when the suite ran it at least
# once; lines Ruby cannot execute (comments, `end`, blank lines) are ignored,
# also in a file no test loaded, where SimpleCov's stand-in coverage gives a
# bare `end` a 0.
#
# The one escape hatch is reviewed in the diff: lines between two `# :nocov:`
# markers are not checked, but only when the block gives its reason as text on
# the opening marker itself (`# :nocov: only runs against the real Mindbody API`).
# Changed lines in a block without a reason fail. Every changed line of a block,
# whatever its hit count, is listed in the report with the block's reason, for
# the reviewer. A marker counts only as a real Ruby comment on a line of its own
# (marker-like text in a string or heredoc is code). A changed file whose markers
# do not pair up fails: its last opening marker has no closing one, and excludes
# nothing.
#
# Writes a Markdown report to stdout and GitHub error annotations to stderr.
# Exit 0: every changed line is covered. 1: uncovered lines, a block without a
# reason, or a changed file with an unclosed block. 2: bad input (a bad ref, a
# resultset that measured nothing, coverage missing a changed file, not matching
# its lines, or giving one file two different line counts).

require 'json'
require 'open3'
require 'optparse'
require 'ripper'

# The check itself; see the comment above. Functions only, so the spec can call each step.
module ChangedLinesCoverage
  # The directories checked. An application checks app/ and lib/; a gem, lib/ alone.
  SCOPE = %w[lib].freeze
  WHERE = SCOPE.map { |dir| "#{dir}/" }.join(' and ')
  INCLUDE = %r{\A(?:#{SCOPE.join('|')})/.+\.(?:rb|rake)\z}m
  SCOPE_DIR = %r{/(?:#{SCOPE.join('|')})/}
  NOCOV = /\A\s*#\s*:nocov:(.*)\z/
  HUNK = /\A@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@/
  # The only refs handed to git: a commit SHA or the fixed defaults. Nothing
  # that starts with `-` matches, so a ref can never be read as a git option.
  REF = /\A(?:\h{7,64}|HEAD(?:\^1)?)\z/
  MAX_ANNOTATIONS = 50

  # Reading what git says changed.
  module Diff
    # [[old path, new path]] for every file changed and not deleted, from
    # `git diff --name-status -z`. With -z git writes each path as it is (never
    # C-quoted) and ends it with a NUL, so any file name comes through whole. A
    # rename or copy has a status like R087 and two paths; anything else has one.
    def changed_files(name_status)
      fields = name_status.split("\0")
      files = []
      until fields.empty?
        status = fields.shift
        paths = fields.shift(status.match?(/\A[RC]/) ? 2 : 1)
        files << [paths.first, paths.last]
      end
      files
    end

    # The new-side line numbers a `git diff -U0` adds or changes, read only from
    # the `@@ -a,b +c,d @@` hunk headers. No other line is read: a file header,
    # or an added line whose text starts with `++ ` (shown as `+++ `) or `@@`
    # (shown as `+@@`), can never be taken for one, because file names come from
    # changed_files.
    def hunk_lines(diff)
      diff.each_line.flat_map do |line|
        m = line.match(HUNK)
        next [] unless m

        start = m[1].to_i
        (start...(start + (m[2] || '1').to_i)).to_a
      end
    end

    # { "path" => [line numbers added or changed] } between two commits, for
    # changed files under SCOPE. One `git diff` per file. A renamed or copied
    # file is diffed blob to blob (old path at base, new path at head), so a new
    # file created at the old path cannot add its lines to the renamed one.
    # --literal-pathspecs: a file name with *, ? or : is a path, not a pattern.
    def changed_lines(base, head)
      status = git('--literal-pathspecs', 'diff', '--name-status', '-z', '-M', '--diff-filter=d',
                   ref!(base), ref!(head), '--', *SCOPE)
      changed = changed_files(status).to_h { |old, new| [new, hunk_lines(file_diff(base, head, old, new))] }
      changed.reject { |_, lines| lines.empty? }
    end

    def file_diff(base, head, old, new)
      options = ['-U0', '--no-color', '--no-ext-diff']
      return git('--literal-pathspecs', 'diff', *options, '-M', base, head, '--', new) if old == new

      git('diff', *options, "#{base}:#{old}", "#{head}:#{new}", '--')
    end
  end

  # Reading SimpleCov's .resultset.json.
  module Coverage
    # SimpleCov's own rule (SimpleCov::Combine::LinesCombiner): counts add up, and a
    # line one run calls not executable stays not executable unless another ran it.
    def merge_lines(first, second)
      return second.dup if first.nil?
      return first.dup if second.nil?

      Array.new([first.size, second.size].max) do |i|
        a = first[i]
        b = second[i]
        sum = a.to_i + b.to_i
        sum.zero? && (a.nil? || b.nil?) ? nil : sum
      end
    end

    # { "app/x.rb" => [hits or nil per line] } for the repository's files, from
    # .resultset.json files. Each file is checked on its own before it is merged,
    # so one suite's hits (RSpec) cannot hide another suite's empty run (Cucumber).
    def load_coverage(paths, repo_files)
      paths.each_with_object({}) do |path, merged|
        own = repository_coverage(read_resultset(path), repo_files)
        begin
          assert_measured!(own)
        rescue ArgumentError => e
          raise ArgumentError, "#{path}: #{e.message}"
        end
        own.each { |file, lines| merge_into!(merged, file, lines) }
      end
    end

    # Adds a file's lines to merged, the way SimpleCov merges runs. Two
    # measurements of one file with different line counts cannot both be of
    # the measured commit: refuse them rather than add up misplaced lines.
    def merge_into!(merged, file, lines)
      have = merged[file]
      if have && lines && have.size != lines.size
        raise ArgumentError, "coverage gives #{file} both #{have.size} and #{lines.size} lines: " \
                             'is one of them from another commit?'
      end

      merged[file] = merge_lines(have, lines)
    end

    # { "absolute/path.rb" => [hits or nil per line] } from one .resultset.json,
    # its runs merged. Both formats: `{ "lines" => [...], "branches" => ... }`
    # (SimpleCov 0.18 and later; branches are not read) and a plain array
    # (older). A file with no coverage entry at all (`{}`, or runs with empty
    # coverage) means that job measured nothing.
    def read_resultset(path) # rubocop:disable Metrics/AbcSize
      runs = JSON.parse(utf8(File.binread(path)))
      raise ArgumentError, "#{path}: not a SimpleCov resultset" unless runs.is_a?(Hash)

      entries = runs.each_value.sum { |run| run.fetch('coverage').size }
      raise ArgumentError, "#{path} has no coverage entries" if entries.zero?

      runs.each_value.with_object({}) do |run, merged|
        run.fetch('coverage').each { |file, data| merge_into!(merged, file, data.is_a?(Hash) ? data['lines'] : data) }
      end
    end

    # { "app/x.rb" => [hits or nil per line] }: the repository's own files only
    # (repo_files, from `git ls-tree` of the measured commit), keyed by their path
    # in the repository and merged across checkout roots (refused when two
    # disagree on the file's line count). Coverage keys are
    # absolute paths on the runner that measured (one checkout root per runner).
    # A checkout root is a prefix under which at least half as many repository
    # files appear as under the busiest root (.simplecov tracks every file in
    # scope), so a dependency's lib/ (/opt/ruby/lib/..., vendor/bundle/.../lib/...)
    # never counts, even when it shares a relative path with a repository file.
    def repository_coverage(coverage, repo_files) # rubocop:disable Metrics/AbcSize
      repo = repo_files.to_h { |file| [file, true] }
      matches = coverage.keys.filter_map do |key|
        relative = repository_path(key, repo)
        relative && [key, key.delete_suffix(relative), relative]
      end
      per_root = matches.map { |_, root, _| root }.tally
      busiest = per_root.values.max.to_i
      matches.each_with_object({}) do |(key, root, relative), merged|
        next if per_root[root] * 2 < busiest

        merge_into!(merged, relative, coverage[key])
      end
    end

    # The repository path a coverage key is or ends with, trying each SCOPE
    # directory in it (a checkout root may itself be called app/ or lib/). A
    # relative key is already relative to the repository: it matches exactly or not at all.
    def repository_path(key, repo)
      return key if repo.key?(key)
      return unless key.start_with?('/')

      from = 0
      while (slash = key.index(SCOPE_DIR, from))
        relative = key[(slash + 1)..]
        return relative if repo.key?(relative)

        from = slash + 1
      end
    end

    # A run where no line of the repository's SCOPE ran at all did not run the
    # suite (no examples, or SimpleCov started too late); every line would look
    # uncovered. Takes repository_coverage, so dependency lines never count.
    def assert_measured!(coverage)
      ran = coverage.each_value.any? { |lines| lines&.any? { |hits| hits.to_i.positive? } }
      raise ArgumentError, "coverage has no executed line in #{WHERE}: did the test suite run?" unless ran
    end

    # The file's coverage, which has one entry per source line (Ruby stops
    # counting at a `__END__` line). Coverage that is truncated, or measured on
    # another version of the file, would misplace lines, so it is refused.
    def matching_lines!(lines, file, source)
      data_end = source.index('__END__')
      return lines if lines.size == source.size || (data_end && lines.size == data_end + 1)

      raise ArgumentError, "coverage of #{file} has #{lines.size} lines, the file has #{source.size}: " \
                           'is it from another commit?'
    end
  end

  # `# :nocov:` blocks and their reasons.
  module Nocov
    # { line inside a `# :nocov:` block (markers included) => line of its opening
    # marker }, { opening marker line => its reason } and the line of an opening
    # marker that is never closed (nil when the markers pair up). An unclosed
    # marker excludes nothing, so a missing closer cannot exempt the rest of the file.
    def nocov(source_lines)
      block_of = {}
      openers = {}
      markers = nocov_markers(source_lines)
      unclosed = markers.pop if markers.size.odd?
      markers.each_slice(2) do |open, close|
        openers[open] = source_lines[open - 1][NOCOV, 1].strip
        (open..close).each { |n| block_of[n] = open }
      end
      [block_of, openers, unclosed]
    end

    # Line numbers of the `# :nocov:` markers. Only a line that is a real Ruby
    # comment counts.
    def nocov_markers(source_lines)
      comments = comment_lines(source_lines)
      source_lines.each_index.filter_map { |i| i + 1 if comments.include?(i + 1) && source_lines[i].match?(NOCOV) }
    end

    # { line number => true } for each line that is only a Ruby comment, from
    # Ripper's tokens: a `#` inside a string or heredoc is not an :on_comment.
    def comment_lines(source_lines)
      Ripper.lex(source_lines.join("\n")).each_with_object({}) do |((line, column), type, _), lines|
        lines[line] = true if type == :on_comment && source_lines[line - 1].to_s[0, column].strip.empty?
      end
    end

    # :no_reason, :ignored, :uncovered, :covered or :not_executable. Any changed
    # line of a block counts as excluded whatever its hit count, markers and
    # lines SimpleCov gives nil included, so a change that only adds markers, or
    # a block in a file no test loaded, still shows the reviewer the exclusion.
    def classify(hits:, opener:, reason:)
      return :no_reason if opener && reason.empty?
      return :ignored if opener
      return :not_executable if hits.nil?

      hits.zero? ? :uncovered : :covered
    end
  end

  # One changed file: what each of its changed lines is, and what to show for it.
  class FileCheck
    include Nocov

    def initialize(lines, source)
      @lines = lines
      @source = source
      @block_of, @openers, @unclosed = nocov(source)
      @stub = line_stub(source)
    end

    def kind(number)
      opener = @block_of[number]
      classify(hits: hits_at(number), opener:, reason: opener && @openers[opener])
    end

    # [[line, code]] to report for a changed line of this kind. A changed line in a
    # `# :nocov:` block is shown with the block's opening marker, which holds its
    # reason, and is shown whatever its hit count: SimpleCov gives every line of a
    # block nil in a file no test loaded.
    def entries(kind, number)
      shown = kind == :uncovered ? [number] : [@block_of[number], number]
      shown.map { |n| [n, @source[n - 1]] }
    end

    # [[line, code]] of an opening marker never closed, or [] when the markers pair up.
    def unclosed
      @unclosed ? [[@unclosed, @source[@unclosed - 1]]] : []
    end

    # The hit count of a line, nil when Ruby cannot execute it. For a tracked
    # file no test loaded, SimpleCov simulates coverage with 0 on every line that
    # is not blank or a comment, a lone `end`, `else` or closing bracket too; a 0
    # on a line Ruby's compiler gives no line event is not executable.
    def hits_at(number)
      hits = @lines[number - 1]
      return nil if hits&.zero? && @stub && @stub[number - 1].nil?

      hits
    end

    # Ruby's own map of the lines it can execute, as Coverage.line_stub gives it
    # for a file: 0 for an executable line, nil otherwise. Compiled, never run;
    # nil when the source does not compile.
    def line_stub(source)
      stub = Array.new(source.size)
      iseqs = [quietly { RubyVM::InstructionSequence.compile(source.join("\n")) }]
      until iseqs.empty?
        iseq = iseqs.pop
        iseq.trace_points.each { |line, event| stub[line - 1] = 0 if event == :line && line.between?(1, stub.size) }
        iseq.each_child { |child| iseqs << child }
      end
      stub
    rescue SyntaxError, EncodingError
      nil
    end

    # Compiler warnings (an unused variable, say) are not this check's output.
    def quietly
      verbose = $VERBOSE
      $VERBOSE = nil
      yield
    ensure
      $VERBOSE = verbose
    end
  end

  # The Markdown report and the GitHub annotations.
  module Report
    REASON_FORM = 'give the reason as text on the opening marker itself, ' \
                  '`# :nocov: <why no test can run this>`; the reviewer sees it here'
    NO_REASON_HEADLINE = "**A changed line is in a `# :nocov:` block without a reason.**\n\n" \
                         "To keep the block, #{REASON_FORM}.\n".freeze
    UNCLOSED_HEADLINE = "**A changed file has a `# :nocov:` marker without a closing marker.**\n\n" \
                        'Add a closing `# :nocov:` where the block ends; until then the block excludes nothing.' \
                        "\n"

    def report(result)
      out = ["## Changed-lines coverage\n", headline(result)]
      result[:uncovered].each { |file, entries| out << code_block(file, entries) }
      section(out, '### `# :nocov:` markers without a closing marker', result[:unclosed])
      section(out, '### Changed lines in a `# :nocov:` block without a reason', result[:no_reason])
      section(out, '### Changed lines excluded by `# :nocov:`: reviewer, check the reason', result[:ignored])
      out.join("\n")
    end

    def headline(result)
      unless failed?(result)
        return "No changed executable line in #{WHERE} to check.\n" if result[:checked].zero?

        return "All #{result[:checked]} changed executable lines in #{WHERE} are run by the test suite.\n"
      end

      return failed_headline(result) if result[:uncovered].empty?

      uncovered = result[:uncovered].values.sum(&:size)
      "**#{uncovered} of #{result[:checked]} changed executable lines are not run by any test.**\n\n" \
        'Add a test that runs them. If no honest test can, wrap them in `# :nocov:` ... `# :nocov:` ' \
        "and #{REASON_FORM}.\n"
    end

    def failed_headline(result)
      result[:no_reason].any? ? NO_REASON_HEADLINE : UNCLOSED_HEADLINE
    end

    def section(out, title, entries_by_file)
      return if entries_by_file.empty?

      out << "#{title}\n"
      entries_by_file.each { |file, entries| out << code_block(file, entries) }
    end

    def ranges(numbers)
      numbers.slice_when { |a, b| b != a + 1 }.map { |r| r.size == 1 ? r.first.to_s : "#{r.first}-#{r.last}" }
    end

    def code_block(file, entries)
      body = entries.map { |n, text| format('%<n>5d  %<text>s', n:, text:) }.join("\n")
      "**`#{file}`** line #{ranges(entries.map(&:first)).join(', ')}\n\n```ruby\n#{body}\n```\n"
    end

    # A value for a workflow-command property such as file=: GitHub reads %, CR,
    # LF, : and , as syntax there, so a file name holding one is percent-encoded.
    def escape_property(value)
      value.to_s.gsub(/[%\r\n:,]/) { |c| format('%%%02X', c.ord) }
    end

    def annotations(result)
      (uncovered_annotations(result) + unclosed_annotations(result) + no_reason_annotations(result))
        .first(MAX_ANNOTATIONS)
    end

    def uncovered_annotations(result)
      result[:uncovered].flat_map do |file, entries|
        entries.map(&:first).slice_when { |a, b| b != a + 1 }.map do |r|
          where = r.size > 1 ? "lines #{r.first}-#{r.last}" : "line #{r.first}"
          "::error file=#{escape_property(file)},line=#{r.first},endLine=#{r.last},title=Not covered by tests::" \
            "Changed #{where} never ran in the test suite"
        end
      end
    end

    def no_reason_annotations(result)
      result[:no_reason].flat_map do |file, entries|
        entries.filter_map do |n, text|
          next unless text.match?(NOCOV)

          "::error file=#{escape_property(file)},line=#{n},title=nocov without a reason::" \
            'Say why no test can run this block on the marker: # :nocov: <reason>'
        end
      end
    end

    def unclosed_annotations(result)
      result[:unclosed].flat_map do |file, entries|
        entries.map do |n, _|
          "::error file=#{escape_property(file)},line=#{n},title=nocov block never closed::" \
            'Add a closing # :nocov: marker where the block ends'
        end
      end
    end
  end

  extend Diff
  extend Coverage
  extend Nocov
  extend Report

  module_function

  # .simplecov's track_files puts every file in scope in the resultset, so a
  # changed file missing from it means the coverage is incomplete: refuse it
  # rather than pass the file unchecked. Coverage is keyed by repository path
  # (see repository_coverage).
  def check(changed:, coverage:, read_source:)
    in_scope = changed.select { |file, _| file.match?(INCLUDE) }
    missing = in_scope.keys.select { |file| coverage[file].nil? }
    raise ArgumentError, "coverage has no data for changed file(s): #{missing.join(', ')}" if missing.any?

    result = { uncovered: {}, unclosed: {}, no_reason: {}, ignored: {}, checked: 0 }
    in_scope.each do |file, numbers|
      source = utf8(read_source.call(file)).lines(chomp: true)
      check_file(result, file, numbers, FileCheck.new(matching_lines!(coverage[file], file, source), source))
    end
    result
  end

  def check_file(result, file, numbers, file_check) # rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity
    result[:unclosed][file] = file_check.unclosed if file_check.unclosed.any?
    numbers.each do |n|
      kind = file_check.kind(n)
      result[:checked] += 1 if %i[covered uncovered].include?(kind)
      (result[kind][file] ||= []).concat(file_check.entries(kind, n)) if result[kind].is_a?(Hash)
    end
    %i[ignored no_reason].each { |k| result[k].transform_values! { |entries| entries.uniq.sort } }
  end

  def failed?(result)
    result[:uncovered].any? || result[:no_reason].any? || result[:unclosed].any?
  end

  def ref!(ref)
    raise ArgumentError, "not a commit SHA, HEAD or HEAD^1: #{ref.inspect}" unless ref.is_a?(String) && ref.match?(REF)

    ref
  end

  # Argument-vector form: no shell sees these arguments. Callers pass refs
  # through ref! and end the arguments with `--` before any pathspec. Output is
  # read as bytes and made valid UTF-8 (see utf8).
  def git(*args)
    out, err, status = Open3.capture3('git', *args, binmode: true)
    raise "git #{args.join(' ')} failed: #{utf8(err)}" unless status.success?

    utf8(out)
  end

  # The text as UTF-8, any invalid byte replaced: a diff or source file holding
  # one (a Latin-1 comment, say) must not stop the check.
  def utf8(text)
    text.dup.force_encoding(Encoding::UTF_8).scrub
  end

  def main(argv)
    base, head, files = parse_args(argv)
    result = run(base, head, files)
    puts report(result)
    annotations(result).each { |a| warn a }
    failed?(result) ? 1 : 0
  rescue StandardError => e
    warn "::error title=Changed-lines coverage::#{e.class}: #{e.message}"
    2
  end

  # [base, head, resultset files]
  def parse_args(argv)
    opts = { base: 'HEAD^1', head: 'HEAD' }
    files = OptionParser.new do |o|
      o.banner = 'usage: changed_lines_coverage.rb [--base REF] [--head REF] RESULTSET...'
      o.on('--base REF') { |v| opts[:base] = v }
      o.on('--head REF') { |v| opts[:head] = v }
    end.parse(argv)
    raise ArgumentError, 'no .resultset.json given' if files.empty?

    [opts[:base], opts[:head], files]
  end

  # The repository's files in scope at the measured commit, which coverage keys
  # are mapped to (see repository_coverage).
  def run(base, head, resultsets)
    ref!(base)
    ref!(head)
    repo_files = git('ls-tree', '-r', '-z', '--name-only', head, '--', *SCOPE)
    check(
      changed: changed_lines(base, head),
      coverage: load_coverage(resultsets, repo_files.split("\0")),
      read_source: ->(file) { git('show', "#{head}:#{file}", '--') }
    )
  end
end

exit ChangedLinesCoverage.main(ARGV.dup) if $PROGRAM_NAME == __FILE__
