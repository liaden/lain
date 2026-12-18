# frozen_string_literal: true

# A static ELF named for a linter, which is all a profile reads to grant it by name.
module StaticLinter
  def self.write(dir, name = "shellcheck")
    fields = [2, 62, 1, 0, 64, 0, 0, 64, 56, 1, 0, 0, 0].pack("S<S<L<Q<Q<Q<L<S<S<S<S<S<S<")
    header = ["\x7FELF".b, [2, 1, 1].pack("C3"), "\0" * 9, fields, [1].pack("L<"), "\0" * 52].join
    File.join(dir, name).tap do |file|
      File.binwrite(file, header)
      File.chmod(0o755, file)
    end
  end
end
