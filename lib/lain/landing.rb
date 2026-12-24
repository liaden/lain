# frozen_string_literal: true

require "pathname"

module Lain
  # Where a path really lands: the real path of its longest existing prefix,
  # with the part not on disk yet appended and cleaned. Cleaning only AFTER
  # resolution matters -- `link/..` is the link target's parent to the kernel,
  # and lexical cleaning would call it the cwd.
  #
  # The filesystem is asked here, through {FileFacts}; {Sensitivity}'s
  # classifier stays lexical by contract, and {Sensitivity::Policy} calls in
  # here only for the paths a call really names.
  module Landing
    # A link whose target does not exist is not a missing file: the target can
    # be created later, outside the root, and the next read would follow it.
    class Dangling < Error; end

    # Links followed before giving up, Linux's own `MAXSYMLINKS`.
    HOPS = 40

    module_function

    # `Pathname#cleanpath` and not `File.expand_path`: it folds `.` and `..`
    # with pure string work and consults neither the filesystem nor `Dir.pwd`.
    # @param path [String]
    # @return [String] the path with dot segments and doubled separators folded
    def lexical(path) = Pathname.new(path).cleanpath.to_s

    # A record, a write check or a bind must name the place itself, never a link to it, or the same file reads as
    # 2 places.
    #
    # @param path [String, #to_s]
    # @return [String] the real path of an absolute one; the path as given when it is relative or cannot be resolved
    def real(path)
      text = path.to_s
      text.start_with?(File::SEPARATOR) ? File.realpath(text) : text
    rescue SystemCallError, ArgumentError
      text
    end

    # @param path [String] absolute
    # @param facts [#symlink?, #exist?, #readlink] what the disk is asked through
    # @return [Walk]
    def walk(path, facts: FileFacts::LIVE) = Walk.of(path, facts)

    # @param path [String] as the call wrote it, uncleaned
    # @param cwd [String] absolute; what a relative path is joined to
    # @param home [String, nil] the lexical home, spelled as configured
    # @param root [String, nil] the lexical project root, spelled as configured
    # @param facts [FileFacts::Live, FileFacts::Recorded] what the disk is asked through
    # @param memo [Hash{String => String}] where each path already resolved in this call landed; a caller judging
    #   many paths of one call shares it, so nested directories are walked once; it never outlives the call
    # @return [Array<String>] the real path first, then the same path re-spelled
    #   under the lexical home and root when their real paths differ, so a rule
    #   anchored on either spelling still matches
    # @raise [Dangling] when the path or a prefix is a link to nothing
    # @raise [SystemCallError] when no prefix resolves
    def of(path, cwd:, home: nil, root: nil, facts: FileFacts::LIVE, memo: {})
      real = resolve(path.start_with?(File::SEPARATOR) ? path : File.join(cwd, path), facts, memo)
      [real, *[home, root].compact.filter_map { |lexical| respell(real, lexical, facts) }]
    end

    # Where a path would land once written: {.of}, except that a dangling link
    # is followed to where its target would be created, each target read
    # against its own link's directory, as the kernel reads it.
    #
    # @param path [String] as the call wrote it, uncleaned
    # @param cwd [String] absolute; what a relative path is joined to
    # @param home [String, nil] the lexical home, spelled as configured
    # @param root [String, nil] the lexical project root, spelled as configured
    # @param hops [Integer] how many dangling links to follow, the kernel's
    #   own symlink limit by default
    # @param facts [FileFacts::Live, FileFacts::Recorded] as on {.of}
    # @param memo [Hash{String => String}] as on {.of}
    # @return (see .of)
    # @raise [Dangling] past `hops` links
    # @raise [SystemCallError] when no prefix resolves
    def eventual(path, cwd:, home: nil, root: nil, hops: HOPS, facts: FileFacts::LIVE, memo: {})
      absolute = path.start_with?(File::SEPARATOR) ? path : File.join(cwd, path)
      of(absolute, cwd:, home:, root:, facts:, memo:)
    rescue Dangling
      raise if hops.zero?

      eventual(through(absolute, facts), cwd:, home:, root:, hops: hops - 1, facts:, memo:)
    end

    # Where a path lands, when that is somewhere other than its own name --
    # what a human or a judge is shown beside the name a call wrote.
    #
    # @param path [String] as the call wrote it
    # @param cwd [String] absolute; what a relative path is joined to
    # @param facts [FileFacts::Live, FileFacts::Recorded] as on {.of}
    # @return [String, nil] nil when it lands on itself or cannot be resolved
    def redirect(path, cwd:, facts: FileFacts::LIVE)
      named = File.expand_path(path, cwd)
      landing = eventual(named, cwd:, facts:).first
      landing unless landing == named
    rescue Error, SystemCallError, ArgumentError, EncodingError
      nil
    end

    def resolve(path, facts, memo)
      memo.fetch(path) { memo[path] = resolved(path, facts, memo) }
    end

    def resolved(path, facts, memo)
      facts.realpath(path)
    rescue Errno::ENOENT
      parent = File.dirname(path)
      raise if parent == path
      raise Dangling, "#{path} is a link to nothing" if facts.symlink?(path)

      lexical(File.join(resolve(parent, facts, memo), File.basename(path)))
    end

    # The deepest prefix that is a link to nothing, swapped for its target.
    # Joined, never expanded: a `..` in the target is left for {.of} to resolve
    # through the filesystem, where it may climb out of another link.
    def through(path, facts)
      link = Pathname.new(path).ascend.map(&:to_s).find { facts.symlink?(_1) && !facts.exist?(_1) }
      raise Dangling, "#{path} is a link to nothing" unless link

      target = facts.readlink(link)
      joined = target.start_with?(File::SEPARATOR) ? target : File.join(facts.realpath(File.dirname(link)), target)
      joined + path.delete_prefix(link)
    end

    def respell(real, lexical, facts)
      respelled(real, lexical, facts.realpath(lexical))
    rescue SystemCallError
      nil
    end

    # @param real [String] a resolved path
    # @param lexical [String] the home or root as configured
    # @param anchor [String] the real path of `lexical`
    # @return [String, nil] `real` spelled under `lexical`; nil when the two
    #   spell alike or `real` lies outside it
    def respelled(real, lexical, anchor)
      return nil if anchor == lexical || !under?(real, anchor)

      File.join(lexical, real.delete_prefix(anchor))
    end

    # A trailing slash is only a spelling, so `/a/` and `/a` answer alike.
    #
    # @param path [String] absolute
    # @param anchor [String] absolute
    # @return [Boolean]
    def under?(path, anchor) = directory(path).start_with?(directory(anchor))

    def directory(path) = path.end_with?(File::SEPARATOR) ? path : "#{path}#{File::SEPARATOR}"

    private_class_method :resolve, :resolved, :through, :respell, :directory
  end
end
