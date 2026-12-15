use v5.26;
use warnings;
use Test2::V0;
use Cwd qw(realpath);
use File::Basename qw(basename dirname);
use File::Copy qw(copy);
use File::Find qw(find);
use File::Glob qw(bsd_glob);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use IPC::Run3 qw(run3);

# Sources replaced without author/update-grammar lose perlier's patches to
# them: the patches must still be applied, that is, revert cleanly.
my $vendor = realpath("$FindBin::RealBin/../vendor/tree-sitter-perl");
my @patches = sort { $a cmp $b } bsd_glob("$vendor/patches/*.patch");

skip_all('the grammar has no patches') if !@patches;
skip_all('git is needed to check the patches') if !eval {
  run3([qw(git --version)], undef, \undef, \undef);
  $? == 0;
};

# A copy, since a later patch may build on an earlier one: each is reverted
# on what reverting the later ones left
my $copy = tempdir(CLEANUP => 1);
find(
  {
    no_chdir => 1,
    wanted => sub {
      return if !-f;
      my $to = $copy . substr($_, length $vendor);
      make_path(dirname($to));
      copy($_, $to) or die "cannot copy $_: $!";
    },
  },
  "$vendor/src",
);

# Keeps git from taking the copy for part of a checkout above it, where it
# would skip every path of a patch without a word
local $ENV{GIT_CEILING_DIRECTORIES} = dirname($copy);
for my $patch (reverse @patches) {
  run3([qw(git -C), $copy, qw(apply -R), $patch], undef, \my $out, \my $err);
  is($?, 0, basename($patch) . ' is applied') or diag($err);
}

done_testing;
