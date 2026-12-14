#!/usr/bin/env perl
# Same output on the second run, through the real command line: copies
# each given directory (the corpus by default), runs perlier --write on the
# copy, then --check, which must find nothing to change. Run on large code
# bases before a release: perl xt/twice.pl ~/src/some-project
use v5.26;
use warnings;
use FindBin;
use File::Temp qw(tempdir);
use IPC::Run3 qw(run3);

my $root = "$FindBin::RealBin/..";
my @dirs = @ARGV ? @ARGV : ("$root/corpus");
my @perlier = (
  $^X,
  "-I$root/blib/lib",
  "-I$root/blib/arch",
  "$root/script/perlier",
);
my $bad = 0;
for my $dir (@dirs) {
  my $copy = tempdir(CLEANUP => 1) . '/copy';
  # Sockets and the like cannot be copied, and need not be
  system("cp -R '$dir' '$copy' 2>/dev/null");
  die "cp $dir failed\n" if !-d $copy;
  my %env = (XDG_CACHE_HOME => tempdir(CLEANUP => 1));
  local @ENV{keys %env} = values %env;
  run3([@perlier, '--write', $copy], undef, \my $out, \my $err);
  run3([@perlier, '--check', $copy], undef, \my $check, \my $check_err);
  # --check names the files it would change on stderr, among warnings on
  # lines: statements left as written, and notes on POD examples
  my @changed = $check_err =~ /^\[warn\] (?!Code style)(.*)$/mg;
  @changed = grep { !/:\d+: / } @changed;
  my @refused = $err =~ /^\[error\] (.*)$/mg;
  my @lines = $err =~ /^\[warn\] (.*:\d+: .*)$/mg;
  my @kept = grep { /: left as written: / } @lines;
  my @notes = grep { !/: left as written: / } @lines;
  s/^\Q$copy\E\/// for @changed, @refused, @kept, @notes;
  say "$dir: ",
    @changed ? scalar(@changed) . ' files change on the second run' : 'stable',
    @refused ? ', ' . scalar(@refused) . ' refused' : '',
    @kept ? ', ' . scalar(@kept) . ' statements left as written' : '',
    @notes ? ', ' . scalar(@notes) . ' notes on POD examples' : '';
  say "  changed: $_" for @changed;
  say "  refused: $_" for @refused;
  say "  left as written: $_" for @kept;
  say "  note: $_" for @notes;
  $bad += @changed;
}
exit($bad ? 1 : 0);
